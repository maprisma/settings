import 'dart:convert';
import 'dart:io';

import 'package:maprisma_manager_core/maprisma_manager_core.dart';
import 'package:maprisma_manager_core/src/shortcuts_kde.dart';
import 'package:maprisma_manager_core/src/shortcuts_native.dart' show kdeNativeSep;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

/// A fake kglobalaccel behind `busctl --user ... call org.kde.kglobalaccel ...`: its state is
/// $HOME/kga.json, every call goes to $HOME/busctl.log (one JSON argv per line), and
/// $HOME/kga-down makes every call fail as when kglobalaccel is not running.
const _fakeBusctl = r'''
import json, os, re, sys

home = os.environ["HOME"]
argv = sys.argv[1:]
with open(os.path.join(home, "busctl.log"), "a") as f:
    f.write(json.dumps(argv) + "\n")
if os.path.exists(os.path.join(home, "kga-down")):
    sys.stderr.write("Call failed: Destination does not exist\n")
    sys.exit(1)
state_file = os.path.join(home, "kga.json")
state = json.load(open(state_file))
i = argv.index("call")
dest, path, iface, method = argv[i + 1:i + 5]
rest = argv[i + 5:]
sig = rest[0] if rest else ""
vals = rest[1:]

def parse(sig, pos):
    t = sig[pos]
    global vals
    if t == "a":
        n = int(vals.pop(0))
        end = skip(sig, pos + 1)
        return [parse(sig, pos + 1)[0] for _ in range(n)], end
    if t == "(":
        out, q = [], pos + 1
        while sig[q] != ")":
            v, q = parse(sig, q)
            out.append(v)
        return out, q + 1
    v = vals.pop(0)
    if t in "iu":
        return int(v), pos + 1
    if t == "b":
        return v == "true", pos + 1
    return v, pos + 1

def skip(sig, pos):
    t = sig[pos]
    if t == "a":
        return skip(sig, pos + 1)
    if t == "(":
        q = pos + 1
        while sig[q] != ")":
            q = skip(sig, q)
        return q + 1
    return pos + 1

args, q = [], 0
while q < len(sig):
    v, q = parse(sig, q)
    args.append(v)

def esc(name):
    return "/component/" + re.sub(r"[^A-Za-z0-9]", "_", name)

def out(t, data):
    print(json.dumps({"type": t, "data": data}))

def save():
    json.dump(state, open(state_file, "w"), indent=1)

comps = state.setdefault("components", {})
if method == "allComponents":
    out("ao", [[esc(c) for c in comps]])
elif method == "allShortcutInfos":
    rows = []
    for c, d in comps.items():
        if esc(c) != path:
            continue
        for a, ad in d["actions"].items():
            rows.append(["default", "Default Context", c, d["friendly"], a, ad["friendly"], list(ad["keys"]), []])
    out("a(ssssssaiai)", [rows])
elif method == "shortcutKeys":
    c, a = args[0][0], args[0][1]
    keys = comps.get(c, {}).get("actions", {}).get(a, {}).get("keys", [])
    out("a(ai)", [[[[k]] for k in keys]])
elif method in ("setForeignShortcutKeys", "setShortcutKeys"):
    c, a = args[0][0], args[0][1]
    act = comps.get(c, {}).get("actions", {}).get(a)
    if act is not None and not os.path.exists(os.path.join(home, "kga-drop")):
        act["keys"] = [st[0][0] for st in args[1] if st[0]]
        save()
    if method == "setShortcutKeys":
        out("a(ai)", [[[[k]] for k in (act or {}).get("keys", [])]])
elif method == "doRegister":
    c, a, cf, af = args[0]
    d = comps.setdefault(c, {"friendly": cf, "actions": {}})
    d["actions"].setdefault(a, {"friendly": af, "keys": []})
    save()
elif method == "unregister":
    c, a = args
    d = comps.get(c)
    if d:
        d["actions"].pop(a, None)
        if not d["actions"]:
            comps.pop(c)
        save()
    out("b", [True])
elif method == "blockGlobalShortcuts":
    state["blocked"] = args[0]
    save()
elif method == "invokeShortcut":
    state.setdefault("invoked", []).append([path, args[0]])
    save()
else:
    sys.stderr.write("Unknown method " + method + "\n")
    sys.exit(1)
''';

const meta = 0x10000000, shift = 0x02000000, ctrl = 0x04000000, alt = 0x08000000;
int key(String c) => c.codeUnitAt(0);
const f4 = 0x01000033, tab = 0x01000001;

const _rc = r'''
[kwin]
_k_friendly_name=KWin
Window Close=Alt+F4\tMeta+Q,Alt+F4,Close Window
Window Fullscreen=Meta+F,none,Make Window Fullscreen
Switch Window Left=none,Meta+Alt+Left,Switch to Window to the Left
Walk Through Windows=Alt+Tab,Alt+Tab\tMeta+Tab,Walk Through Windows
Odd Key=Launch (C)\tMeta+°,none,Odd
Plus=Meta++,Meta++,Zoom In
Volume=Volume Up,Volume Up,Increase Volume

[kwin][$InverseAction]
Walk Through Windows=Walk Through Windows (Reverse)

[plasmashell]
_k_friendly_name=plasmashell
activate application launcher=Meta\tAlt+F1,Meta\tAlt+F1,Activate Application Launcher

[services][net.local.konsole-1.desktop]
_launch=Meta+K

[services][maprisma-launcher-0-1468b4e8.desktop]
_launch=Meta+Shift+A

[services][maprisma-settings-sc-sc-1-deadbeef.desktop]
_launch=Meta+Y

[services][org.kde.spectacle.desktop]
RectangularRegionScreenShot=Meta+Shift+S
''';

final class _Kde {
  _Kde(this.w) {
    w.writeFile(p.join(w.dir, 'fake_busctl.py'), _fakeBusctl);
    w.fake('busctl', 'exec /usr/bin/python3 "${p.join(w.dir, 'fake_busctl.py')}" "\$@"');
    w.writeFile(p.join(w.home, '.config/kglobalshortcutsrc'), _rc);
    final apps = p.join(w.home, '.local/share/applications');
    w.writeFile(p.join(apps, 'net.local.konsole-1.desktop'), '[Desktop Entry]\nType=Application\nName=My Konsole\nExec=konsole\n');
    w.writeFile(p.join(apps, 'maprisma-launcher-0-1468b4e8.desktop'), '[Desktop Entry]\nType=Application\nName=Claude Code\nExec=claude\n');
    w.writeFile(p.join(apps, 'org.kde.dolphin.desktop'), '[Desktop Entry]\nType=Application\nName=Dolphin\nExec=dolphin\nX-KDE-Shortcuts=Meta+E\n');
    w.writeFile(
        p.join(w.root, 'usr/share/kglobalaccel/org.kde.spectacle.desktop'),
        '[Desktop Entry]\nType=Application\nName=Spectacle\nExec=spectacle\nX-KDE-Shortcuts=Print,Meta+Shift+S\nActions=RectangularRegionScreenShot;\n'
        '[Desktop Action RectangularRegionScreenShot]\nName=Capture Rectangular Region\nX-KDE-Shortcuts=Meta+Shift+Print\n');
    ctx = Ctx(paths: w.paths, environment: w.env(desktop: 'KDE', extra: {'XDG_DATA_DIRS': '/usr/share'}));
    kde = KdeShortcuts(ctx)..retryPause = Duration.zero;
  }

  final World w;
  late final Ctx ctx;
  late final KdeShortcuts kde;

  /// A leftover own .desktop file (from an earlier run).
  void ownLeftover() => w.writeFile(p.join(apps, 'maprisma-settings-sc-sc-1-deadbeef.desktop'), '[Desktop Entry]\nType=Application\nName=Ours\nExec=true\n');

  String get stateFile => p.join(w.home, 'kga.json');
  String get logFile => p.join(w.home, 'busctl.log');
  String get sidecar => p.join(w.home, '.config/maprisma-settings/shortcuts-kde-applied.json');
  String get apps => p.join(w.home, '.local/share/applications');

  /// kglobalaccel running with these components: {component: (friendly, {action: (friendly, keys)})}.
  void running(Map<String, (String, Map<String, (String, List<int>)>)> comps) {
    File(stateFile).writeAsStringSync(jsonEncode({
      'components': {
        for (final c in comps.entries)
          c.key: {
            'friendly': c.value.$1,
            'actions': {
              for (final a in c.value.$2.entries) a.key: {'friendly': a.value.$1, 'keys': a.value.$2},
            },
          },
      },
    }));
  }

  void standard() => running({
        'kwin': (
          'KWin',
          {
            'Window Close': ('Close Window', [alt | f4, meta | key('Q')]),
            'Window Fullscreen': ('Make Window Fullscreen', [meta | key('F')]),
            'Walk Through Windows': ('Walk Through Windows', [alt | tab]),
          }
        ),
        'net.local.konsole-1.desktop': ('My Konsole', {'_launch': ('My Konsole', [meta | key('K')])}),
        'maprisma-launcher-0-1468b4e8.desktop': ('Claude Code', {'_launch': ('Claude Code', [meta | shift | key('A')])}),
      });

  void down() => File(p.join(w.home, 'kga-down')).writeAsStringSync('');
  void up() {
    final f = File(p.join(w.home, 'kga-down'));
    if (f.existsSync()) f.deleteSync();
  }

  Map<String, dynamic> get bus => jsonDecode(File(stateFile).readAsStringSync()) as Map<String, dynamic>;
  List<int> keysOf(String comp, String action) =>
      [for (final k in (bus['components'][comp]['actions'][action]['keys'] as List)) k as int];

  List<List<String>> get calls => !File(logFile).existsSync()
      ? []
      : [for (final l in File(logFile).readAsLinesSync()) if (l.isNotEmpty) (jsonDecode(l) as List).cast<String>()];
  List<String> get methods => [for (final c in calls) c[c.indexOf('call') + 4]];
  List<String> get writes => [for (final m in methods) if (!const {'allComponents', 'allShortcutInfos', 'shortcutKeys'}.contains(m)) m];
  void clearLog() {
    if (File(logFile).existsSync()) File(logFile).deleteSync();
  }

  Map<String, dynamic>? get applied => File(sidecar).existsSync() ? jsonDecode(File(sidecar).readAsStringSync()) as Map<String, dynamic> : null;
}

Map<String, dynamic> _state({List<Map<String, dynamic>> custom = const [], List<Map<String, dynamic>> overrides = const [], List<Map<String, dynamic>> disabled = const []}) =>
    {'custom': custom, 'overrides': overrides, 'disabled': disabled};

String _cid(Map<String, dynamic> e) => shortcutComboId(e['combo'] as Map<String, dynamic>);
String _c(List<String> mods, String k) => shortcutComboId(makeShortcutCombo(mods, k)!);

void main() {
  late World w;
  late _Kde k;
  setUp(() {
    w = World.create();
    k = _Kde(w);
  });
  tearDown(() => w.dispose());

  group('keys', () {
    test('Qt codes and combos both ways', () {
      expect(comboToQt(makeShortcutCombo(['SUPER', 'SHIFT'], 'Q')!), meta | shift | key('Q'));
      expect(comboToQt(makeShortcutCombo(['ALT'], 'F4')!), alt | f4);
      expect(comboToQt(makeShortcutCombo(['SUPER'], 'Return')!), meta | 0x01000004);
      expect(comboToQt(makeShortcutCombo(['SUPER'], 'code:42')!), isNull);
      expect(qtToCombo(meta | ctrl | key('L')), {'mods': ['SUPER', 'CTRL'], 'key': 'L'});
      expect(qtToCombo(0x01000072), {'mods': <String>[], 'key': 'XF86AudioRaiseVolume'});
      expect(qtToCombo(meta | 0xb0), isNull); // Meta+° has no keysym name here
      expect(kdeTextToQt('Meta+Shift+Q'), meta | shift | key('Q'));
      expect(kdeTextToQt('Meta++'), meta | 0x2b);
      expect(kdeTextToQt('Meta+PgUp'), meta | 0x01000016);
      expect(kdeTextToQt('Volume Up'), 0x01000072);
      expect(kdeTextToQt('Launch (C)'), 0x010000ae);
      expect(kdeTextToQt('Touchpad Toggle'), -1);
      expect(kdeTextToQt('Hyper+Q'), isNull);
      expect(kdeKeysToQt(r'none'), isEmpty);
      expect(kdeKeysToQt('Alt+F4\tMeta+Q'), [
        [alt | f4],
        [meta | key('Q')],
      ]);
      expect(qtToLabel(meta | shift | key('A')), 'Meta+Shift+A');
      expect(kdeComponentPath('org.kde.spectacle.desktop'), '/component/org_kde_spectacle_desktop');
    });

    test('kglobalshortcutsrc groups', () {
      final g = parseKGlobalShortcutsRc(_rc);
      expect(g.keys, containsAll(['kwin', 'plasmashell', 'services/net.local.konsole-1.desktop']));
      expect(g.keys.where((n) => n.contains(r'$InverseAction')), isEmpty);
      expect(g['kwin']!['Walk Through Windows'], r'Alt+Tab,Alt+Tab\tMeta+Tab,Walk Through Windows');
    });
  });

  group('validNative', () {
    test('component and action id', () {
      expect(k.kde.validNative('kwin\u001fWindow Close'), isTrue);
      expect(k.kde.validNative('KDE Keyboard Layout Switcher\u001fSwitch to Next Keyboard Layout'), isTrue);
      expect(k.kde.validNative('org.kde.spectacle.desktop\u001fRectangularRegionScreenShot'), isTrue);
      expect(k.kde.validNative('kwin\u001fMaprisma Tiling: Height +100'), isTrue);
      expect(k.kde.validNative('kwin'), isFalse);
      expect(k.kde.validNative('kwin\u001f'), isFalse);
      expect(k.kde.validNative('\u001fWindow Close'), isFalse);
      expect(k.kde.validNative('kwin\u001fa\u001fb'), isFalse);
      expect(k.kde.validNative('kwin\u001fWindow\nClose'), isFalse);
      expect(k.kde.validNative('kw/in\u001fWindow Close'), isFalse);
      expect(k.kde.validNative('kwin\u001f${'x' * 201}'), isFalse);
      expect(k.kde.validNative('${'c' * 129}\u001fx'), isFalse);
      expect(k.kde.validNative('maprisma-settings-sc-a-00000000.desktop\u001f_launch'), isFalse);
    });

    test('built-in actions are valid native values', () {
      final b = k.kde.builtinActions();
      expect(b.length, greaterThan(20));
      for (final a in b) {
        expect(k.kde.validNative(a['value']!), isTrue, reason: a['value']);
        expect(editableShortcutCategories, contains(a['category']));
      }
      expect(b.map((a) => a['value']), containsAll(['kwin\u001fWindow Close', 'ksmserver\u001fLock Session', 'kwin\u001fOverview']));
    });
  });

  group('read', () {
    test('from the file when kglobalaccel is not running', () async {
      k.down();
      k.ownLeftover();
      final r = await k.kde.read();
      Map<String, dynamic> one(String value, String cid) => r.firstWhere((e) => e['action_value'] == value && _cid(e) == cid);
      // several keys on one action: one entry each
      final close = r.where((e) => e['action_value'] == 'kwin\u001fWindow Close').toList();
      expect(close.map(_cid), unorderedEquals([_c(['ALT'], 'F4'), _c(['SUPER'], 'Q')]));
      expect(close.first['description'], 'Close Window');
      expect(close.first['source_label'], 'KWin');
      expect(close.first['origin'], 'kde');
      expect(close.first['action_kind'], 'native');
      // no keys: left out; unknown names and Meta alone left out, the others stay
      expect(r.where((e) => e['action_value'] == 'kwin\u001fSwitch Window Left'), isEmpty);
      expect(r.where((e) => e['action_value'] == 'kwin\u001fOdd Key'), isEmpty);
      expect(one('kwin\u001fPlus', _c(['SUPER'], 'plus'))['description'], 'Zoom In');
      expect(one('kwin\u001fVolume', _c([], 'XF86AudioRaiseVolume')), isNotNull);
      final launcher = one('plasmashell\u001factivate application launcher', _c(['ALT'], 'F1'));
      expect(launcher['source_label'], 'Plasma');
      // services: net.local and Launcher ones are the user's
      final konsole = one('net.local.konsole-1.desktop', _c(['SUPER'], 'K'));
      expect(konsole['action_kind'], 'launch');
      expect(konsole['description'], 'My Konsole');
      expect(konsole['origin'], 'user');
      expect(konsole['source_label'], 'Custom');
      final claude = one('maprisma-launcher-0-1468b4e8.desktop', _c(['SUPER', 'SHIFT'], 'A'));
      expect(claude['origin'], 'user');
      expect(claude['source_label'], 'Maprisma Launcher');
      // desktop-file defaults and the file's [services] override of them
      expect(one('org.kde.spectacle.desktop', _c([], 'Print'))['source_label'], 'Spectacle');
      final region = r.where((e) => e['action_value'] == 'org.kde.spectacle.desktop\u001fRectangularRegionScreenShot').toList();
      expect(region.map(_cid), [_c(['SUPER', 'SHIFT'], 'S')]);
      expect(region.single['description'], 'Capture Rectangular Region');
      expect(region.single['origin'], 'kde');
      // ours are hidden
      expect(r.where((e) => '${e['action_value']}'.contains(kdeOwnPrefix)), isEmpty);
      expect(r.where((e) => _cid(e) == _c(['SUPER'], 'Y')), isEmpty);
    });

    test('live from kglobalaccel, ours hidden', () async {
      k.standard();
      final bus = k.bus;
      bus['components']['$kdeOwnPrefix' 'x-00000000.desktop'] = {
        'friendly': 'Maprisma Settings',
        'actions': {
          '_launch': {
            'friendly': 'Ours',
            'keys': [meta | key('Y')],
          },
        },
      };
      File(k.stateFile).writeAsStringSync(jsonEncode(bus));
      final r = await k.kde.read();
      expect(r.where((e) => e['action_value'] == 'kwin\u001fWindow Close').map(_cid), unorderedEquals([_c(['ALT'], 'F4'), _c(['SUPER'], 'Q')]));
      expect(r.where((e) => _cid(e) == _c(['SUPER'], 'Y')), isEmpty);
      expect(r.firstWhere((e) => e['action_value'] == 'net.local.konsole-1.desktop')['description'], 'My Konsole');
      expect(k.writes, isEmpty);
    });
  });

  group('apply', () {
    test('empty state with kglobalaccel down: nothing to do, no error', () async {
      k.down();
      await k.kde.apply(_state());
      expect(k.writes, isEmpty);
      expect(k.applied, isNull);
    });

    test('a change with kglobalaccel down is refused clearly', () async {
      k.down();
      await expectLater(
        k.kde.apply(_state(disabled: [
          {'mods': ['SUPER'], 'key': 'Q'},
        ])),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'unavailable').having((e) => e.message, 'message', contains('kglobalaccel'))),
      );
      expect(k.applied, isNull);
    });

    test('override moves one key, keeps the others, and comes back exactly', () async {
      k.standard();
      final ov = _state(overrides: [
        {
          'id': 'ov-1',
          'orig_mods': ['SUPER'],
          'orig_key': 'Q',
          'mods': ['SUPER', 'SHIFT'],
          'key': 'W',
          'description': 'Close Window',
          'action_kind': 'native',
          'action_value': 'kwin\u001fWindow Close',
        },
      ]);
      await k.kde.apply(ov);
      expect(k.keysOf('kwin', 'Window Close'), [alt | f4, meta | shift | key('W')]);
      final set = k.calls.where((c) => c.contains('setForeignShortcutKeys')).toList();
      expect(set, hasLength(1));
      expect(set.single.sublist(set.single.indexOf('call') + 5),
          ['asa(ai)', '4', 'kwin', 'Window Close', '', '', '2', '1', '${alt | f4}', '1', '${meta | shift | key('W')}']);
      expect(k.calls.first.sublist(0, 5), ['--user', '--auto-start=no', '--json=short', '--timeout=5', 'call']);
      expect(k.applied!['actions']['kwin\u001fWindow Close'], {
        'before': [
          [alt | f4],
          [meta | key('Q')],
        ],
        'set': [
          [alt | f4],
          [meta | shift | key('W')],
        ],
      });
      // read shows the original keys (the override comes from shortcuts-kde.json)
      final r = await k.kde.read();
      expect(r.where((e) => e['action_value'] == 'kwin\u001fWindow Close').map(_cid), unorderedEquals([_c(['ALT'], 'F4'), _c(['SUPER'], 'Q')]));

      // idempotent: the same state again writes nothing
      k.clearLog();
      await k.kde.apply(ov);
      expect(k.writes, isEmpty);

      // removed: the action gets its old keys back, the sidecar goes
      await k.kde.apply(_state());
      expect(k.keysOf('kwin', 'Window Close'), [alt | f4, meta | key('Q')]);
      expect(k.applied, isNull);
      expect(k.writes, ['setForeignShortcutKeys']);
    });

    test('disable takes the key off and restore gives it back; untouched actions are not written', () async {
      k.standard();
      await k.kde.apply(_state(disabled: [
        {'mods': ['ALT'], 'key': 'F4'},
      ]));
      expect(k.keysOf('kwin', 'Window Close'), [meta | key('Q')]);
      expect(k.keysOf('kwin', 'Window Fullscreen'), [meta | key('F')]);
      final targets = [for (final c in k.calls) if (c.contains('setForeignShortcutKeys')) c[c.indexOf('call') + 8]];
      expect(targets, ['Window Close']);
      // the disabled key still shows (as disabled, through the state) with its action
      expect((await k.kde.read()).where((e) => _cid(e) == _c(['ALT'], 'F4')), hasLength(1));
      await k.kde.apply(_state());
      expect(k.keysOf('kwin', 'Window Close'), [alt | f4, meta | key('Q')]);
      expect(k.applied, isNull);
    });

    test('a key changed in System Settings meanwhile is the action\'s own', () async {
      k.standard();
      await k.kde.apply(_state(disabled: [
        {'mods': ['ALT'], 'key': 'F4'},
      ]));
      final bus = k.bus;
      bus['components']['kwin']['actions']['Window Close']['keys'] = [meta | key('X')];
      File(k.stateFile).writeAsStringSync(jsonEncode(bus));
      k.clearLog();
      await k.kde.apply(_state());
      expect(k.keysOf('kwin', 'Window Close'), [meta | key('X')]);
      expect(k.writes, isEmpty);
      expect(k.applied, isNull);
    });

    test('custom command: own .desktop + _launch; key taken from its holder and given back on remove', () async {
      k.standard();
      k.ownLeftover();
      w.fake('kbuildsycoca6', 'echo sycoca >> "\$HOME/sycoca.log"');
      final st = _state(custom: [
        {
          'id': 'sc-1',
          'mods': ['SUPER'],
          'key': 'Q',
          'description': 'Terminal',
          'action_kind': 'command',
          'action_value': r'kitty --hold sh -c "echo $HOME 100%"',
        },
      ]);
      await k.kde.apply(st);
      final own = Directory(k.apps).listSync().map((f) => p.basename(f.path)).where((n) => n.startsWith(kdeOwnPrefix) && n != 'maprisma-settings-sc-sc-1-deadbeef.desktop').toList();
      expect(own, hasLength(1));
      final comp = own.single;
      expect(comp, matches(RegExp(r'^maprisma-settings-sc-sc-1-[0-9a-f]{8}\.desktop$')));
      final text = File(p.join(k.apps, comp)).readAsStringSync();
      expect(text, contains('Name=Terminal\n'));
      expect(text, contains(r'Exec=sh -c "kitty --hold sh -c \\"echo \\$HOME 100%%\\""'));
      expect(text, contains('X-KDE-GlobalAccel-CommandShortcut=true'));
      expect(k.keysOf(comp, '_launch'), [meta | key('Q')]);
      // Meta+Q left Window Close (which keeps Alt+F4)
      expect(k.keysOf('kwin', 'Window Close'), [alt | f4]);
      expect(File(p.join(w.home, 'sycoca.log')).existsSync(), isTrue);
      final ws = k.writes;
      expect(ws, containsAllInOrder(['unregister', 'setForeignShortcutKeys', 'doRegister', 'setForeignShortcutKeys', 'setShortcutKeys']));
      final reg = k.calls.firstWhere((c) => c.contains('doRegister'));
      expect(reg.sublist(reg.indexOf('call') + 5), ['as', '4', comp, '_launch', 'Maprisma Settings', 'Terminal']);
      final present = k.calls.firstWhere((c) => c.contains('setShortcutKeys'));
      expect(present.last, '6');
      // the stale own file from before was removed
      expect(File(p.join(k.apps, 'maprisma-settings-sc-sc-1-deadbeef.desktop')).existsSync(), isFalse);
      expect(k.applied!['custom'][comp], {
        'id': 'sc-1',
        'keys': [
          [meta | key('Q')],
        ],
      });
      // ours do not show in read
      expect((await k.kde.read()).where((e) => '${e['action_value']}'.startsWith(kdeOwnPrefix)), isEmpty);

      // idempotent
      k.clearLog();
      await k.kde.apply(st);
      expect(k.writes, isEmpty);

      // removed: file, registration and Window Close's Meta+Q come back
      await k.kde.apply(_state());
      expect(File(p.join(k.apps, comp)).existsSync(), isFalse);
      expect((k.bus['components'] as Map).containsKey(comp), isFalse);
      expect(k.keysOf('kwin', 'Window Close'), [alt | f4, meta | key('Q')]);
      expect(k.applied, isNull);
      // the user's own and the Launcher's files are never touched
      expect(File(p.join(k.apps, 'net.local.konsole-1.desktop')).existsSync(), isTrue);
      expect(File(p.join(k.apps, 'maprisma-launcher-0-1468b4e8.desktop')).existsSync(), isTrue);
    });

    test('custom launch uses gtk-launch; a changed key keeps the component', () async {
      k.standard();
      w.fake('gtk-launch', 'exit 0');
      Map<String, dynamic> st(String keyName) => _state(custom: [
            {
              'id': 'sc-2',
              'mods': ['SUPER', 'ALT'],
              'key': keyName,
              'description': 'Files',
              'action_kind': 'launch',
              'action_value': p.join(k.apps, 'org.kde.dolphin.desktop'),
            },
          ]);
      await k.kde.apply(st('D'));
      final comp = (k.applied!['custom'] as Map).keys.single as String;
      expect(File(p.join(k.apps, comp)).readAsStringSync(), contains('Exec=gtk-launch -- org.kde.dolphin.desktop\n'));
      expect(k.keysOf(comp, '_launch'), [meta | alt | key('D')]);
      await k.kde.apply(st('E'));
      expect((k.applied!['custom'] as Map).keys.single, comp);
      expect(k.keysOf(comp, '_launch'), [meta | alt | key('E')]);
    });

    test('custom launch without gtk-launch: kioclient exec gets "--" before the target', () async {
      k.standard();
      final odd = p.join(w.home, 'apps', '-odd.desktop');
      w.writeFile(odd, '[Desktop Entry]\nType=Application\nName=Odd\nExec=odd\n');
      await k.kde.apply(_state(custom: [
        {
          'id': 'sc-k',
          'mods': ['SUPER', 'ALT'],
          'key': 'K',
          'description': 'Odd',
          'action_kind': 'launch',
          'action_value': odd,
        },
      ]));
      final comp = (k.applied!['custom'] as Map).keys.single as String;
      expect(File(p.join(k.apps, comp)).readAsStringSync(), contains('Exec=kioclient exec -- $odd\n'));
    });

    test('custom native adds a key to that action', () async {
      k.standard();
      await k.kde.apply(_state(custom: [
        {
          'id': 'sc-3',
          'mods': ['SUPER', 'CTRL'],
          'key': 'F',
          'description': 'Full screen',
          'action_kind': 'native',
          'action_value': 'kwin\u001fWindow Fullscreen',
        },
      ]));
      expect(k.keysOf('kwin', 'Window Fullscreen'), [meta | key('F'), meta | ctrl | key('F')]);
      await k.kde.apply(_state());
      expect(k.keysOf('kwin', 'Window Fullscreen'), [meta | key('F')]);
    });

    test('Maprisma Launcher keys are not taken', () async {
      k.standard();
      await expectLater(
        k.kde.apply(_state(disabled: [
          {'mods': ['SUPER', 'SHIFT'], 'key': 'A'},
        ])),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'refused')),
      );
      expect(k.keysOf('maprisma-launcher-0-1468b4e8.desktop', '_launch'), [meta | shift | key('A')]);
      expect(k.writes, isEmpty);
    });

    test('KDE refusing the keys is an error', () async {
      k.standard();
      File(p.join(w.home, 'kga-drop')).writeAsStringSync('');
      await expectLater(
        k.kde.apply(_state(disabled: [
          {'mods': ['ALT'], 'key': 'F4'},
        ])),
        throwsA(isA<RouteError>().having((e) => e.code, 'code', 'failed')),
      );
      expect(k.applied, isNull);
    });
  });

  group('test and capture', () {
    test('native invokes the action, unavailable without kglobalaccel', () async {
      k.standard();
      await k.kde.test('native', 'kwin\u001fWindow Close');
      expect(k.bus['invoked'], [
        ['/component/kwin', 'Window Close'],
      ]);
      k.down();
      await expectLater(k.kde.test('native', 'kwin\u001fWindow Close'), throwsA(isA<RouteError>().having((e) => e.code, 'code', 'unavailable')));
    });

    test('command and launch start detached', () async {
      w.fake('sh', 'echo "\$2" > "\$HOME/sh.out"');
      w.fake('gtk-launch', 'echo "\$2" > "\$HOME/gtk.out"');
      await k.kde.test('command', 'echo hi');
      await k.kde.test('launch', 'org.kde.dolphin.desktop');
      Future<String> wait(String name) async {
        final f = File(p.join(w.home, name));
        for (var i = 0; i < 100 && !f.existsSync(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        return f.readAsStringSync().trim();
      }

      expect(await wait('sh.out'), 'echo hi');
      expect(await wait('gtk.out'), 'org.kde.dolphin.desktop');
      await expectLater(k.kde.test('launch', 'missing.desktop'), throwsA(isA<RouteError>()));
    });

    test('launch test without gtk-launch hands kioclient "--" before a target starting with "-"', () async {
      w.fake('kioclient', 'printf "%s\\n" "\$@" > "\$HOME/kio.out"');
      w.writeFile(p.join(k.apps, '-x.desktop'), '[Desktop Entry]\nType=Application\nName=X\nExec=x\n');
      await k.kde.test('launch', '-x.desktop');
      final f = File(p.join(w.home, 'kio.out'));
      for (var i = 0; i < 100 && (!f.existsSync() || f.lengthSync() == 0); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(f.readAsLinesSync(), ['exec', '--', p.join(k.apps, '-x.desktop')]);
    });

    test('capture blocks the global shortcuts', () async {
      k.standard();
      expect(await k.kde.capture(true), isTrue);
      expect(k.bus['blocked'], isTrue);
      final c = k.calls.last;
      expect(c.sublist(c.indexOf('call') + 1), ['org.kde.kglobalaccel', '/kglobalaccel', 'org.kde.KGlobalAccel', 'blockGlobalShortcuts', 'b', 'true']);
      expect(await k.kde.capture(false), isFalse);
      expect(k.bus['blocked'], isFalse);
      k.down();
      expect(await k.kde.capture(true), isFalse);
    });
  });

  test('read-only probe of the real kglobalshortcutsrc', () async {
    final home = Platform.environment['HOME'] ?? '';
    final rc = File(p.join(home, '.config/kglobalshortcutsrc'));
    if (home.isEmpty || !rc.existsSync()) {
      markTestSkipped('no real kglobalshortcutsrc');
      return;
    }
    // Real HOME but an empty PATH: no busctl, so only files are read.
    final ctx = Ctx(paths: Paths.fromEnvironment({'HOME': home}), environment: {'HOME': home, 'PATH': '', 'XDG_DATA_DIRS': '/usr/local/share:/usr/share'});
    final r = await KdeShortcuts(ctx).read();
    stdout.writeln('real kglobalshortcutsrc: ${r.length} shortcuts');
    for (final e in r.take(8)) {
      stdout.writeln('  ${shortcutComboLabel(e['combo'] as Map<String, dynamic>)} | ${e['description']} | ${e['source_label']} | ${e['origin']} | ${e['action_kind']} ${'${e['action_value']}'.replaceAll(kdeNativeSep, ' / ')}');
    }
    expect(r, isNotEmpty);
  });
}
