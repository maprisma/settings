/// Shortcuts backend for KDE Plasma 6: kglobalaccel (D-Bus) + kglobalshortcutsrc + own .desktop custom commands.
///
/// kglobalaccel owns ~/.config/kglobalshortcutsrc and rewrites it, so every change goes through
/// its D-Bus interface (`busctl --user --auto-start=no`). The file is only read: when kglobalaccel
/// is not running (another session) [KdeShortcuts.read] falls back to it.
///
/// What Maprisma Settings changes:
/// - a `custom` shortcut is an own `maprisma-settings-sc-<id>-<hash>.desktop` in the user's
///   applications folder whose `_launch` key is registered with kglobalaccel (as System Settings
///   does for its command shortcuts); a custom `native` shortcut is one more key on that action;
/// - an `override` moves one key of a kglobalaccel action to another key, a `disabled` entry
///   takes a key off its action; the action's other keys stay. A key bound here leaves the
///   action that had it.
/// What an action had before is kept in `shortcuts-kde-applied.json` next to the state, so
/// taking an override or a disabled entry out gives the action exactly its old keys back.
/// Only actions whose keys really change are written: re-registering many components at once
/// once crashed kwin_wayland.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'applications.dart' show ApplicationsService;
import 'bar_cosmic.dart' show atomicWrite;
import 'context.dart';
import 'paths.dart' show appFolder;
import 'shortcuts.dart' show makeShortcutCombo, shortcutComboId;
import 'shortcuts_native.dart';
import 'translations.dart';

/// File names of the .desktop files Maprisma Settings writes (also their kglobalaccel component).
const kdeOwnPrefix = 'maprisma-settings-sc-';

/// The sidecar with what [KdeShortcuts.apply] changed.
const kdeAppliedFile = 'shortcuts-kde-applied.json';

const _service = 'org.kde.kglobalaccel';
const _rootPath = '/kglobalaccel';
const _rootIface = 'org.kde.KGlobalAccel';
const _componentIface = 'org.kde.kglobalaccel.Component';
const _launchAction = '_launch';

// Messages (plain English: these are not in the translation catalogs yet).
const _msgUnavailable = "KDE's shortcut service (kglobalaccel) is not running: shortcuts can be changed in a Plasma session";
const _msgNoBusctl = 'busctl not found';

// --- Qt key codes -----------------------------------------------------------------------------

const qtMeta = 0x10000000, qtShift = 0x02000000, qtCtrl = 0x04000000, qtAlt = 0x08000000, qtKeypad = 0x20000000;
const _qtModBits = {'SUPER': qtMeta, 'SHIFT': qtShift, 'CTRL': qtCtrl, 'ALT': qtAlt};
const _kdeModNames = {'meta': qtMeta, 'shift': qtShift, 'ctrl': qtCtrl, 'alt': qtAlt, 'num': qtKeypad};

/// (XKB keysym name as the Shortcuts page uses it, Qt::Key, KDE's portable text).
const _keyTable = <(String, int, String)>[
  ('Escape', 0x01000000, 'Esc'),
  ('Tab', 0x01000001, 'Tab'),
  ('BackSpace', 0x01000003, 'Backspace'),
  ('Return', 0x01000004, 'Return'),
  ('KP_Enter', 0x01000005, 'Enter'),
  ('Insert', 0x01000006, 'Ins'),
  ('Delete', 0x01000007, 'Del'),
  ('Pause', 0x01000008, 'Pause'),
  ('Print', 0x01000009, 'Print'),
  ('Home', 0x01000010, 'Home'),
  ('End', 0x01000011, 'End'),
  ('Left', 0x01000012, 'Left'),
  ('Up', 0x01000013, 'Up'),
  ('Right', 0x01000014, 'Right'),
  ('Down', 0x01000015, 'Down'),
  ('Page_Up', 0x01000016, 'PgUp'),
  ('Page_Down', 0x01000017, 'PgDown'),
  ('Menu', 0x01000055, 'Menu'),
  ('space', 0x20, 'Space'),
  ('apostrophe', 0x27, "'"),
  ('plus', 0x2b, '+'),
  ('comma', 0x2c, ','),
  ('minus', 0x2d, '-'),
  ('period', 0x2e, '.'),
  ('slash', 0x2f, '/'),
  ('semicolon', 0x3b, ';'),
  ('less', 0x3c, '<'),
  ('equal', 0x3d, '='),
  ('numbersign', 0x23, '#'),
  ('bracketleft', 0x5b, '['),
  ('backslash', 0x5c, r'\'),
  ('bracketright', 0x5d, ']'),
  ('grave', 0x60, '`'),
  ('ssharp', 0xdf, 'ß'),
  ('udiaeresis', 0xdc, 'Ü'),
  ('odiaeresis', 0xd6, 'Ö'),
  ('adiaeresis', 0xc4, 'Ä'),
  ('XF86AudioLowerVolume', 0x01000070, 'Volume Down'),
  ('XF86AudioMute', 0x01000071, 'Volume Mute'),
  ('XF86AudioRaiseVolume', 0x01000072, 'Volume Up'),
  ('XF86AudioPlay', 0x01000080, 'Media Play'),
  ('XF86AudioStop', 0x01000081, 'Media Stop'),
  ('XF86AudioPrev', 0x01000082, 'Media Previous'),
  ('XF86AudioNext', 0x01000083, 'Media Next'),
  ('XF86AudioPause', 0x01000085, 'Media Pause'),
  ('XF86MonBrightnessUp', 0x010000b2, 'Monitor Brightness Up'),
  ('XF86MonBrightnessDown', 0x010000b3, 'Monitor Brightness Down'),
  ('XF86KbdLightOnOff', 0x010000b4, 'Keyboard Light On/Off'),
  ('XF86KbdBrightnessUp', 0x010000b5, 'Keyboard Brightness Up'),
  ('XF86KbdBrightnessDown', 0x010000b6, 'Keyboard Brightness Down'),
  ('XF86ScreenSaver', 0x010000ba, 'Screensaver'),
  ('XF86Calculator', 0x010000cb, 'Calculator'),
  ('XF86AudioMicMute', 0x01000113, 'Microphone Mute'),
];

final Map<int, String> _qtToXkb = {for (final k in _keyTable.reversed) k.$2: k.$1};
final Map<String, int> _xkbToQt = {for (final k in _keyTable) k.$1: k.$2};
final Map<String, int> _kdeTextToQt = {
  for (final k in _keyTable) k.$3.toLowerCase(): k.$2,
  'escape': 0x01000000,
  'backtab': 0x01000001, // Shift+Backtab is Shift+Tab
  'insert': 0x01000006,
  'delete': 0x01000007,
  'page up': 0x01000016,
  'page down': 0x01000017,
  for (var i = 0; i < 10; i++) 'launch ($i)': 0x010000a2 + i,
  for (var i = 0; i < 6; i++) 'launch (${String.fromCharCode(97 + i)})': 0x010000ac + i,
};

/// The Qt key code (modifier bits included) of a Shortcuts page combo, or null.
int? comboToQt(Map<String, dynamic> combo) {
  if ('${combo['then'] ?? ''}'.isNotEmpty) return null;
  final key = '${combo['key'] ?? ''}';
  int? code = _xkbToQt[key];
  if (RegExp(r'^[A-Za-z0-9]$').hasMatch(key)) code = key.toUpperCase().codeUnitAt(0);
  final f = RegExp(r'^F([1-9]|[12][0-9]|3[0-5])$').firstMatch(key);
  if (f != null) code = 0x01000030 + int.parse(f[1]!) - 1;
  if (code == null) return null;
  for (final m in (combo['mods'] as List?) ?? const []) {
    final bit = _qtModBits['$m'];
    if (bit == null) return null;
    code = code! | bit;
  }
  return code;
}

/// A Qt key code as a Shortcuts page combo, or null when the page cannot show that key.
Map<String, dynamic>? qtToCombo(int stroke) {
  if (stroke <= 0 || stroke & qtKeypad != 0 || stroke & ~0x1fffffff != 0) return null;
  final code = stroke & 0x01ffffff;
  String? key;
  if (code >= 65 && code <= 90 || code >= 48 && code <= 57) {
    key = String.fromCharCode(code);
  } else if (code >= 0x01000030 && code <= 0x01000052) {
    key = 'F${code - 0x01000030 + 1}';
  } else {
    key = _qtToXkb[code];
  }
  if (key == null) return null;
  return makeShortcutCombo([
    for (final e in _qtModBits.entries)
      if (stroke & e.value != 0) e.key,
  ], key);
}

/// One stroke of KDE's portable text (`Meta+Shift+Q`, `Meta++`, `Volume Up`) as a Qt key code.
/// Unknown modifiers give null; a key name this table does not know gives -1 ("some key").
int? kdeTextToQt(String text) {
  final t = text.trim();
  if (t.isEmpty || t.toLowerCase() == 'none') return null;
  String key, mods;
  if (t == '+') {
    key = '+';
    mods = '';
  } else if (t.endsWith('++')) {
    key = '+';
    mods = t.substring(0, t.length - 2);
  } else {
    final i = t.lastIndexOf('+');
    key = i < 0 ? t : t.substring(i + 1);
    mods = i < 0 ? '' : t.substring(0, i);
  }
  if (key.isEmpty) return null;
  var code = 0;
  for (final m in mods.split('+')) {
    if (m.isEmpty) continue;
    final bit = _kdeModNames[m.trim().toLowerCase()];
    if (bit == null) return null;
    code |= bit;
  }
  final f = RegExp(r'^F([1-9]|[12][0-9]|3[0-5])$').firstMatch(key);
  final int k;
  if (f != null) {
    k = 0x01000030 + int.parse(f[1]!) - 1;
  } else if (_kdeTextToQt[key.toLowerCase()] case final known?) {
    k = known;
  } else if (key.runes.length == 1) {
    // Qt::Key of a printable character is its upper-case code point.
    k = key.toUpperCase().runes.first;
  } else {
    return -1;
  }
  return code | k;
}

/// KDE's key list (`Meta+Q\tAlt+F4`, `none`) as key sequences (lists of strokes).
List<List<int>> kdeKeysToQt(String text) {
  final out = <List<int>>[];
  for (final one in text.split('\t')) {
    final s = one.trim();
    if (s.isEmpty || s.toLowerCase() == 'none') continue;
    final strokes = <int>[];
    for (final part in s.split(', ')) {
      final c = kdeTextToQt(part);
      if (c == null) {
        strokes.clear();
        break;
      }
      strokes.add(c);
    }
    if (strokes.isNotEmpty) out.add(strokes);
  }
  return out;
}

/// Short readable text of a Qt stroke for messages.
String qtToLabel(int stroke) {
  final combo = qtToCombo(stroke);
  if (combo == null) return '0x${stroke.toRadixString(16)}';
  return [
    for (final m in combo['mods'] as List) m == 'SUPER' ? 'Meta' : '${'$m'[0]}${'$m'.substring(1).toLowerCase()}',
    '${combo['key']}',
  ].join('+');
}

// --- kglobalaccel actions -----------------------------------------------------------------------

/// One kglobalaccel action and its keys (sequences of Qt strokes).
final class KdeAction {
  KdeAction({
    required this.component,
    required this.componentName,
    required this.action,
    required this.actionName,
    required this.keys,
  });

  final String component;
  final String componentName;
  final String action;
  final String actionName;
  List<List<int>> keys;

  String get id => '$component$kdeNativeSep$action';
  bool get isService => component.endsWith('.desktop');
}

/// Same keys, compared by their first strokes (the D-Bus listing has only those); -1 (a key the
/// file names in a way this backend does not parse) matches any.
bool _sameKeys(List<List<int>> a, List<List<int>> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].isEmpty || b[i].isEmpty) return false;
    final x = a[i].first, y = b[i].first;
    if (x != -1 && y != -1 && x != y) return false;
  }
  return true;
}

bool _single(List<int> seq, int code) => seq.isNotEmpty && seq.first == code && (seq.length == 1 || seq.skip(1).every((s) => s == 0));

List<List<int>> _copyKeys(List<List<int>> keys) => [for (final k in keys) List<int>.of(k)];

List<List<int>> _keysFromJson(Object? raw) => [
      if (raw is List)
        for (final seq in raw)
          if (seq is List && seq.isNotEmpty && seq.every((v) => v is int)) seq.cast<int>().toList(),
    ];

/// The D-Bus object path kglobalaccel gives a component (non-alphanumerics become `_`).
String kdeComponentPath(String component) => '/component/${component.replaceAll(RegExp(r'[^A-Za-z0-9]'), '_')}';

// --- busctl -------------------------------------------------------------------------------------

final class _BusError implements Exception {
  _BusError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// busctl arguments for a value of D-Bus type `as`.
List<String> _asArg(List<String> v) => ['${v.length}', ...v];

/// busctl arguments for `a(ai)`.
List<String> _keysArg(List<List<int>> keys) {
  final real = [for (final seq in keys) if (seq.isNotEmpty && seq.every((s) => s > 0)) seq];
  return [
    '${real.length}',
    for (final seq in real) ...['${seq.length}', for (final s in seq) '$s'],
  ];
}

List<List<int>> _keysFromBus(Object? raw) => [
      if (raw is List)
        for (final st in raw)
          if (st is List && st.isNotEmpty && st.first is List)
            if ([for (final v in st.first as List) if (v is int && v != 0) v] case final seq when seq.isNotEmpty) seq,
    ];

// --- desktop files ------------------------------------------------------------------------------

/// The groups of a .desktop file: `Desktop Entry` and `Desktop Action <id>` (no localized keys).
Map<String, Map<String, String>> _desktopGroups(String text) {
  final out = <String, Map<String, String>>{};
  Map<String, String>? cur;
  for (final raw in text.split('\n')) {
    final l = raw.trim();
    if (l.isEmpty || l.startsWith('#')) continue;
    if (l.startsWith('[') && l.endsWith(']')) {
      cur = out.putIfAbsent(l.substring(1, l.length - 1), () => {});
      continue;
    }
    final i = l.indexOf('=');
    if (cur == null || i <= 0) continue;
    final k = l.substring(0, i).trim();
    if (k.contains('[')) continue;
    cur.putIfAbsent(k, () => _unescapeDesktop(l.substring(i + 1).trim()));
  }
  return out;
}

String _escapeDesktop(String value) =>
    value.replaceAll('\\', r'\\').replaceAll('\n', r'\n').replaceAll('\r', r'\r').replaceAll('\t', r'\t');

String _unescapeDesktop(String value) => value.replaceAllMapped(
      RegExp(r'\\([snrt\\])'),
      (m) => switch (m[1]) {
        's' => ' ',
        'n' => '\n',
        'r' => '\r',
        't' => '\t',
        _ => '\\',
      },
    );

/// X-KDE-Shortcuts (`Print,Meta+Shift+S` or tab separated) as key sequences.
List<List<int>> _desktopShortcuts(String? v) => v == null ? [] : kdeKeysToQt(v.replaceAll(',', '\t'));

// --- kglobalshortcutsrc -------------------------------------------------------------------------

/// KConfig value escapes (`\t`, `\s`, `\\`, `\n`, `\r`, `\,`).
String _unescapeKConfig(String v) => v.replaceAllMapped(
      RegExp(r'\\(.)'),
      (m) => switch (m[1]) {
        't' => '\t',
        's' => ' ',
        'n' => '\n',
        'r' => '\r',
        _ => m[1]!,
      },
    );

/// A KConfig list (`a,b\,c`) split at unescaped commas, each item unescaped.
List<String> _kconfigList(String v) {
  final items = <String>[];
  final cur = StringBuffer();
  for (var i = 0; i < v.length; i++) {
    final c = v[i];
    if (c == r'\' && i + 1 < v.length) {
      cur
        ..write(c)
        ..write(v[i + 1]);
      i++;
    } else if (c == ',') {
      items.add(_unescapeKConfig(cur.toString()));
      cur.clear();
    } else {
      cur.write(c);
    }
  }
  items.add(_unescapeKConfig(cur.toString()));
  return items;
}

/// Groups of kglobalshortcutsrc by their path (`[kwin]` → `kwin`, `[services][x.desktop]` →
/// `services/x.desktop`); other nestings (`[kwin][$InverseAction]`) are left out.
Map<String, Map<String, String>> parseKGlobalShortcutsRc(String text) {
  final out = <String, Map<String, String>>{};
  Map<String, String>? cur;
  final header = RegExp(r'\[([^\]]*)\]');
  for (final raw in text.split('\n')) {
    final l = raw.trimRight();
    if (l.trim().isEmpty || l.trimLeft().startsWith('#')) continue;
    if (l.startsWith('[')) {
      final names = [for (final m in header.allMatches(l)) m[1]!];
      cur = null;
      if (names.map((n) => '[$n]').join() != l.trim()) continue;
      if (names.length == 1 && names.first != 'services') {
        cur = out.putIfAbsent(names.first, () => {});
      } else if (names.length == 2 && names.first == 'services') {
        cur = out.putIfAbsent('services/${names[1]}', () => {});
      }
      continue;
    }
    final i = l.indexOf('=');
    if (cur == null || i <= 0) continue;
    final key = l.substring(0, i).replaceFirst(RegExp(r'\[\$[a-z]+\]$'), '').trim();
    cur[key] = l.substring(i + 1);
  }
  return out;
}

// --- the backend --------------------------------------------------------------------------------

typedef _Own = ({String id, String name, String exec, int code});
typedef _Plan = ({Map<String, List<List<int>>> want, Map<String, _Own> customs});

final class KdeShortcuts implements NativeShortcuts {
  KdeShortcuts(this.ctx);

  final Ctx ctx;

  /// The pause before a new custom key KDE dropped is registered again (tests: zero).
  Duration retryPause = const Duration(milliseconds: 1500);

  @override
  String get id => 'kde';

  String get rcFile => p.join(ctx.paths.config, 'kglobalshortcutsrc');
  String get appliedFile => p.join(ctx.paths.config, appFolder, kdeAppliedFile);
  String get appsDir => ctx.paths.apps;

  static final _launcherRe = RegExp(r'^maprisma-launcher-[0-9]+(?:-[0-9a-f]{8})?\.desktop$');
  static bool isOwnComponent(String c) => c.startsWith(kdeOwnPrefix) && c.endsWith('.desktop');
  static bool isLauncherComponent(String c) => _launcherRe.hasMatch(c);
  static bool isUserComponent(String c) => isLauncherComponent(c) || (c.startsWith('net.local.') && c.endsWith('.desktop'));

  // --- D-Bus ---

  Future<List<Object?>> _bus(String path, String iface, String method, [List<String> args = const []]) async {
    if (ctx.runner.which('busctl') == null) throw _BusError(_msgNoBusctl);
    final r = await ctx.runner.run([
      'busctl', '--user', '--auto-start=no', '--json=short', '--timeout=5', //
      'call', _service, path, iface, method, ...args,
    ], timeout: const Duration(seconds: 8));
    if (!r.ok) throw _BusError(r.stderr.trim().isNotEmpty ? r.stderr.trim() : 'busctl $method failed (${r.code})');
    final out = r.stdout.trim();
    if (out.isEmpty) return const [];
    try {
      final decoded = jsonDecode(out);
      if (decoded is Map && decoded['data'] is List) return decoded['data'] as List<Object?>;
    } on FormatException {
      // below
    }
    throw _BusError('busctl $method: unexpected answer');
  }

  Future<List<Object?>> _root(String method, [List<String> args = const []]) => _bus(_rootPath, _rootIface, method, args);

  List<String> _actionId(String component, String action, [String componentName = '', String actionName = '']) =>
      [component, action, componentName, actionName];

  Future<List<List<int>>> _liveKeys(String component, String action) async =>
      _keysFromBus((await _root('shortcutKeys', ['as', ..._asArg(_actionId(component, action))])).firstOrNull);

  Future<void> _setKeys(String component, String action, List<List<int>> keys) =>
      _root('setForeignShortcutKeys', ['asa(ai)', ..._asArg(_actionId(component, action)), ..._keysArg(keys)]);

  /// Every action kglobalaccel has, or null when it cannot be reached.
  Future<List<KdeAction>?> _liveActions() async {
    final List<Object?> comps;
    try {
      comps = await _root('allComponents');
    } on _BusError {
      return null;
    }
    final paths = [for (final v in (comps.firstOrNull as List?) ?? const []) if (v is String) v];
    final out = <KdeAction>[];
    for (final path in paths) {
      List<Object?> infos;
      try {
        infos = await _bus(path, _componentIface, 'allShortcutInfos');
      } on _BusError {
        continue;
      }
      for (final row in (infos.firstOrNull as List?) ?? const []) {
        if (row is! List || row.length < 7) continue;
        final s = [for (var i = 0; i < 6; i++) '${row[i]}'];
        // KGlobalShortcutInfo: context, context name, component, component name, action, action
        // name, keys, default keys. (Should a build put the action first: the context is `default`.)
        final actionFirst = s[4] == 'default' && s[0] != 'default';
        out.add(KdeAction(
          component: s[2],
          componentName: s[3],
          action: actionFirst ? s[0] : s[4],
          actionName: actionFirst ? s[1] : s[5],
          keys: [for (final k in (row[6] as List?) ?? const []) if (k is int && k != 0) [k]],
        ));
      }
    }
    return out;
  }

  // --- files ---

  List<String> get _dataDirs {
    final dirs = (ctx.environment['XDG_DATA_DIRS'] ?? '').split(':').where((d) => d.startsWith('/')).toList();
    return [ctx.paths.data, for (final d in dirs.isEmpty ? const ['/usr/local/share', '/usr/share'] : dirs) ctx.paths.sys(d)];
  }

  List<String> get _appDirs => ApplicationsService(ctx).appDirs;

  String? _readText(String path, {int maxBytes = 512 * 1024}) {
    try {
      final f = File(path);
      if (!f.existsSync() || f.lengthSync() > maxBytes) return null;
      return f.readAsStringSync();
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// A .desktop file by id: kglobalaccel's own folders first, then the applications folders.
  String? _findDesktop(String id) {
    if (id.contains('/') || !id.endsWith('.desktop')) return null;
    for (final dir in [for (final d in _dataDirs) p.join(d, 'kglobalaccel'), ..._appDirs]) {
      final f = p.join(dir, id);
      if (File(f).existsSync()) return f;
    }
    return null;
  }

  final Map<String, Map<String, Map<String, String>>?> _desktopCache = {};

  Map<String, Map<String, String>>? _desktop(String id) => _desktopCache.putIfAbsent(id, () {
        final path = _findDesktop(id);
        final text = path == null ? null : _readText(path);
        return text == null ? null : _desktopGroups(text);
      });

  String _appName(String id) => _desktop(id)?['Desktop Entry']?['Name'] ?? id.replaceFirst(RegExp(r'\.desktop$'), '');

  /// The actions as kglobalaccel would load them: kglobalshortcutsrc plus the X-KDE-Shortcuts of
  /// the desktop files in the kglobalaccel folders and of the [services] the file names.
  List<KdeAction> _fileActions() {
    final text = _readText(rcFile, maxBytes: 2 * 1024 * 1024);
    final groups = text == null ? <String, Map<String, String>>{} : parseKGlobalShortcutsRc(text);
    final out = <KdeAction>[];
    for (final e in groups.entries) {
      if (e.key.startsWith('services/')) continue;
      final friendly = e.value['_k_friendly_name'];
      final compName = friendly == null || friendly.isEmpty ? e.key : _unescapeKConfig(friendly);
      for (final a in e.value.entries) {
        if (a.key == '_k_friendly_name') continue;
        final parts = _kconfigList(a.value);
        out.add(KdeAction(
          component: e.key,
          componentName: compName,
          action: a.key,
          actionName: parts.length > 2 && parts[2].isNotEmpty ? parts[2] : a.key,
          keys: kdeKeysToQt(parts.first),
        ));
      }
    }
    final services = <String>{};
    for (final d in _dataDirs) {
      final dir = Directory(p.join(d, 'kglobalaccel'));
      try {
        if (!dir.existsSync()) continue;
        for (final f in dir.listSync()) {
          if (f.path.endsWith('.desktop')) services.add(p.basename(f.path));
        }
      } on FileSystemException {
        continue;
      }
    }
    for (final g in groups.keys) {
      if (g.startsWith('services/')) services.add(g.substring('services/'.length));
    }
    for (final comp in services.toList()..sort()) {
      final desk = _desktop(comp);
      final entry = desk?['Desktop Entry'] ?? const <String, String>{};
      final name = entry['Name'] ?? comp;
      final actions = <String, KdeAction>{};
      KdeAction make(String aid, String aName, List<List<int>> keys) =>
          KdeAction(component: comp, componentName: name, action: aid, actionName: aName, keys: keys);
      if (entry.containsKey('X-KDE-Shortcuts')) actions[_launchAction] = make(_launchAction, name, _desktopShortcuts(entry['X-KDE-Shortcuts']));
      for (final ae in (desk ?? const <String, Map<String, String>>{}).entries) {
        if (!ae.key.startsWith('Desktop Action ') || !ae.value.containsKey('X-KDE-Shortcuts')) continue;
        final aid = ae.key.substring('Desktop Action '.length);
        actions[aid] = make(aid, ae.value['Name'] ?? aid, _desktopShortcuts(ae.value['X-KDE-Shortcuts']));
      }
      // The file's [services] entry holds the active keys, over the desktop file's defaults.
      for (final kv in (groups['services/$comp'] ?? const <String, String>{}).entries) {
        final keys = kdeKeysToQt(_unescapeKConfig(kv.value));
        final known = actions[kv.key];
        if (known != null) {
          known.keys = keys;
        } else {
          actions[kv.key] = make(kv.key, kv.key == _launchAction ? name : (desk?['Desktop Action ${kv.key}']?['Name'] ?? kv.key), keys);
        }
      }
      out.addAll(actions.values);
    }
    return out;
  }

  // --- sidecar ---

  /// `{version: 1, actions: {"comp<US>action": {before, set}}, custom: {"component": {id, keys}}}`,
  /// keys as lists of Qt stroke lists.
  Map<String, dynamic> _loadApplied() {
    final text = _readText(appliedFile);
    if (text != null) {
      try {
        final raw = jsonDecode(text);
        if (raw is Map) {
          return {
            'version': 1,
            'actions': <String, dynamic>{
              if (raw['actions'] is Map)
                for (final e in (raw['actions'] as Map).entries)
                  if (e.value is Map)
                    '${e.key}': {
                      'before': _keysFromJson((e.value as Map)['before']),
                      'set': _keysFromJson((e.value as Map)['set']),
                    },
            },
            'custom': <String, dynamic>{
              if (raw['custom'] is Map)
                for (final e in (raw['custom'] as Map).entries)
                  if (e.value is Map && isOwnComponent('${e.key}'))
                    '${e.key}': {'id': '${(e.value as Map)['id'] ?? ''}', 'keys': _keysFromJson((e.value as Map)['keys'])},
            },
          };
        }
      } on FormatException {
        // a broken sidecar counts as empty
      }
    }
    return {'version': 1, 'actions': <String, dynamic>{}, 'custom': <String, dynamic>{}};
  }

  void _saveApplied(Map<String, dynamic> s) {
    if ((s['actions'] as Map).isEmpty && (s['custom'] as Map).isEmpty) {
      if (File(appliedFile).existsSync()) File(appliedFile).deleteSync();
      return;
    }
    atomicWrite(appliedFile, '${const JsonEncoder.withIndent('  ').convert(s)}\n');
  }

  /// An action's keys without Maprisma Settings' change: what it had before, while it still has
  /// what was set. A key changed since (in System Settings) counts as the action's own.
  List<List<int>> _baseline(KdeAction a, Map<String, dynamic> applied) {
    final rec = (applied['actions'] as Map)[a.id] as Map?;
    if (rec != null && _sameKeys(a.keys, rec['set'] as List<List<int>>)) return _copyKeys(rec['before'] as List<List<int>>);
    return _copyKeys(a.keys);
  }

  // --- read ---

  @override
  Future<List<Map<String, dynamic>>> read() async {
    _desktopCache.clear();
    final actions = await _liveActions() ?? _fileActions();
    final applied = _loadApplied();
    final out = <Map<String, dynamic>>[];
    for (final a in actions) {
      if (isOwnComponent(a.component)) continue;
      final seen = <String>{};
      for (final seq in _baseline(a, applied)) {
        if (seq.isEmpty) continue;
        final combo = qtToCombo(seq.first);
        if (combo == null || seq.skip(1).any((s) => s != 0) || !seen.add(shortcutComboId(combo))) continue;
        out.add(_entry(a, combo));
      }
    }
    return out;
  }

  Map<String, dynamic> _entry(KdeAction a, Map<String, dynamic> combo) {
    final service = a.isService;
    final user = service && isUserComponent(a.component);
    final launch = service && a.action == _launchAction;
    final appName = service ? _appName(a.component) : '';
    final compLabel = switch (a.component) {
      'plasmashell' => 'Plasma',
      'kwin' => 'KWin',
      _ => service ? appName : (a.componentName.isNotEmpty ? a.componentName : a.component),
    };
    final sourceLabel = isLauncherComponent(a.component) ? 'Maprisma Launcher' : (user ? 'Custom' : compLabel);
    final description = launch ? appName : (a.actionName.isNotEmpty ? a.actionName : a.action);
    return {
      'combo': combo,
      'description': description,
      'action_kind': launch ? 'launch' : 'native',
      'action_value': launch ? a.component : a.id,
      'summary': launch ? appName : '$compLabel: $description',
      'file': service ? (_findDesktop(a.component) ?? a.component) : rcFile,
      'origin': user ? 'user' : 'kde',
      'source_label': sourceLabel,
    };
  }

  // --- apply ---

  String _ownComponent(String id, String exec) {
    final slug = id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return '$kdeOwnPrefix${slug.length > 48 ? slug.substring(0, 48) : slug}-${_hash(exec)}.desktop';
  }

  static String _hash(String text) {
    var h = 0x811c9dc5;
    for (final b in utf8.encode(text)) {
      h = ((h ^ b) * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  /// An Exec argument quoted as the desktop entry spec wants it (`%` doubled).
  static String _execArg(String a) {
    final pct = a.replaceAll('%', '%%');
    if (a.isNotEmpty && RegExp(r'^[A-Za-z0-9_./:@+=,-]+$').hasMatch(a)) return pct;
    return '"${pct.replaceAllMapped(RegExp(r'[\\"`$]'), (m) => '\\${m[0]}')}"';
  }

  List<String>? _desktopActionArgv(String desktopRef, String actionId) {
    final path = desktopRef.startsWith('/') ? desktopRef : _findDesktop(p.basename(desktopRef));
    if (path == null) return null;
    final text = _readText(path);
    if (text == null) return null;
    final targetSection = '[Desktop Action $actionId]';
    var inSection = false;
    String? rawExec;
    String? actionName;
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.startsWith('[') && line.endsWith(']')) {
        inSection = line == targetSection;
        continue;
      }
      if (!inSection) continue;
      if (line.startsWith('Name=') && actionName == null) {
        actionName = line.substring(5).trim();
      } else if (line.startsWith('Exec=')) {
        rawExec = line.substring(5).trim();
      }
    }
    if (rawExec == null || rawExec.isEmpty) return null;
    final tokens = _splitDesktopExec(rawExec);
    if (tokens.isEmpty) return null;
    final out = <String>[];
    for (final tok in tokens) {
      if (const {'%f', '%F', '%u', '%U', '%i', '%d', '%D', '%n', '%N', '%v', '%m'}.contains(tok)) continue;
      final expanded = tok
          .replaceAll('%%', '\u0000')
          .replaceAll('%c', actionName ?? p.basenameWithoutExtension(path))
          .replaceAll('%k', path)
          .replaceAll(RegExp(r'%[fFuUdDnNickvm]'), '')
          .replaceAll('\u0000', '%');
      if (expanded.isNotEmpty || out.isNotEmpty) out.add(expanded);
    }
    return out.isEmpty ? null : out;
  }

  static List<String> _splitDesktopExec(String exec) {
    final out = <String>[];
    final buf = StringBuffer();
    var inQuotes = false;
    var hasToken = false;
    for (var i = 0; i < exec.length; i++) {
      final ch = exec[i];
      if (inQuotes) {
        if (ch == '\\' && i + 1 < exec.length) {
          buf.write(exec[++i]);
        } else if (ch == '"') {
          inQuotes = false;
        } else {
          buf.write(ch);
        }
      } else if (ch == '"') {
        inQuotes = true;
        hasToken = true;
      } else if (ch == ' ' || ch == '\t') {
        if (hasToken) {
          out.add(buf.toString());
          buf.clear();
          hasToken = false;
        }
      } else {
        if (ch == '\\' && i + 1 < exec.length) {
          buf.write(exec[++i]);
        } else {
          buf.write(ch);
        }
        hasToken = true;
      }
    }
    if (hasToken) out.add(buf.toString());
    return out;
  }

  (String, String?) _splitLaunchTarget(String value) {
    final idx = value.lastIndexOf(':');
    if (idx > 0 && value.substring(0, idx).endsWith('.desktop')) {
      return (value.substring(0, idx), value.substring(idx + 1));
    }
    return (value, null);
  }

  String _execFor(String kind, String value) {
    if (kind == 'launch') {
      final (desktopRef, actionId) = _splitLaunchTarget(value);
      if (actionId != null) {
        final argv = _desktopActionArgv(desktopRef, actionId);
        if (argv != null) return argv.map(_execArg).join(' ');
      }
      final id = p.basename(desktopRef);
      final path = desktopRef.startsWith('/') ? desktopRef : (_findDesktop(id) ?? desktopRef);
      if (ctx.runner.which('kioclient') != null) {
        // `--`: a target that starts with "-" is a file, never a kioclient option
        return 'kioclient exec -- ${_execArg(path)}';
      }
      final inApps = !desktopRef.startsWith('/') || _appDirs.contains(p.dirname(desktopRef));
      if (inApps && id.endsWith('.desktop') && ctx.runner.which('gtk-launch') != null) return 'gtk-launch -- ${_execArg(id)}';
      return 'kioclient exec -- ${_execArg(path)}';
    }
    return 'sh -c ${_execArg(value)}';
  }

  String _desktopText(_Own o) => '[Desktop Entry]\n'
      'Type=Application\n'
      'Name=${_escapeDesktop(o.name)}\n'
      'Exec=${_escapeDesktop(o.exec)}\n'
      'NoDisplay=true\n'
      'X-KDE-GlobalAccel-CommandShortcut=true\n'
      'X-Maprisma-Settings-Id=${_escapeDesktop(o.id)}\n';

  /// What [state] asks for: the new keys of every action it touches, and the own components.
  _Plan _plan(Map<String, dynamic> state, Map<String, KdeAction> byId, Map<String, List<List<int>>> base) {
    final want = <String, List<List<int>>>{};
    List<List<int>> edit(String id) => want.putIfAbsent(id, () => _copyKeys(base[id]!));
    final customs = <String, _Own>{};
    void addCustom(String id, String name, String kind, String value, int code) {
      final exec = _execFor(kind, value);
      customs[_ownComponent(id, exec)] = (id: id, name: name.isEmpty ? value : name, exec: exec, code: code);
    }

    int needCode(Map<String, dynamic> combo, Object? what) =>
        comboToQt(combo) ?? (throw RouteError('bad_params', trf('KDE cannot bind the keys of “{0}”', [what])));

    final takenOff = <int>{};
    final claimed = <int, String?>{}; // key -> the action that gets it (null: an own component)

    for (final sc in ((state['custom'] as List?) ?? const []).whereType<Map>()) {
      final combo = makeShortcutCombo((sc['mods'] as List?) ?? const [], sc['key']);
      if (combo == null) continue;
      final kind = '${sc['action_kind']}', value = '${sc['action_value']}';
      final code = needCode(combo, sc['description']);
      if (kind == 'native') {
        // A desktop action on new keys: one more key on that action.
        if (!byId.containsKey(value)) continue;
        final keys = edit(value);
        if (!keys.any((k) => _single(k, code))) keys.add([code]);
        claimed[code] = value;
        continue;
      }
      addCustom('${sc['id']}', '${sc['description'] ?? ''}', kind, value, code);
      claimed[code] = null;
    }

    for (final ov in ((state['overrides'] as List?) ?? const []).whereType<Map>()) {
      final orig = makeShortcutCombo((ov['orig_mods'] as List?) ?? const [], ov['orig_key'], allowMouse: true);
      final combo = makeShortcutCombo((ov['mods'] as List?) ?? const [], ov['key']);
      if (orig == null || combo == null) continue;
      final origCode = comboToQt(orig);
      final code = needCode(combo, ov['description']);
      final kind = '${ov['action_kind']}', value = '${ov['action_value']}';
      String? target;
      if (kind == 'native' && byId.containsKey(value)) target = value;
      if (kind == 'launch') {
        final sid = '${p.basename(value)}$kdeNativeSep$_launchAction';
        if (byId.containsKey(sid) && origCode != null && base[sid]!.any((k) => _single(k, origCode))) target = sid;
      }
      if (target == null) {
        // Another action on the new keys: the old keys go, an own component takes the new ones.
        if (origCode != null) takenOff.add(origCode);
        addCustom('${ov['id']}', '${ov['description'] ?? ''}', kind, value, code);
        claimed[code] = null;
        continue;
      }
      if (isLauncherComponent(byId[target]!.component)) {
        throw RouteError('refused', tr('This shortcut belongs to Maprisma Launcher: change it in Maprisma Launcher'));
      }
      final keys = edit(target);
      final i = origCode == null ? -1 : keys.indexWhere((k) => _single(k, origCode));
      if (i >= 0) {
        keys[i] = [code];
      } else if (!keys.any((k) => _single(k, code))) {
        keys.add([code]);
      }
      claimed[code] = target;
    }

    for (final dis in ((state['disabled'] as List?) ?? const []).whereType<Map>()) {
      final combo = makeShortcutCombo((dis['mods'] as List?) ?? const [], dis['key'], allowMouse: true);
      final code = combo == null ? null : comboToQt(combo);
      if (code != null) takenOff.add(code);
    }

    // Switched-off keys leave their actions; a key bound elsewhere leaves its old holder.
    for (final a in byId.values) {
      final drop = <int>{
        for (final k in want[a.id] ?? base[a.id]!)
          if (k.isNotEmpty && (takenOff.contains(k.first) || (claimed.containsKey(k.first) && claimed[k.first] != a.id))) k.first,
      };
      if (drop.isEmpty) continue;
      if (isLauncherComponent(a.component)) {
        throw RouteError('refused', trf('{0}: a Maprisma Launcher shortcut, change it in Maprisma Launcher', [drop.map(qtToLabel).join(', ')]));
      }
      edit(a.id).removeWhere((k) => k.isNotEmpty && drop.contains(k.first));
    }
    return (want: want, customs: customs);
  }

  @override
  Future<void> apply(Map<String, dynamic> state) async {
    _desktopCache.clear();
    final applied = _loadApplied();
    final appliedActions = applied['actions'] as Map<String, dynamic>;
    final appliedCustom = applied['custom'] as Map<String, dynamic>;
    final liveList = await _liveActions();
    final live = liveList != null;
    final byId = <String, KdeAction>{
      for (final a in liveList ?? _fileActions())
        if (!isOwnComponent(a.component)) a.id: a,
    };
    Map<String, List<List<int>>> baseOf() => {for (final a in byId.values) a.id: _baseline(a, applied)};
    var base = baseOf();
    var plan = _plan(state, byId, base);
    try {
      if (live) {
        // The listing has first strokes only: the actions we touch get their exact keys.
        for (final id in {...plan.want.keys, ...appliedActions.keys}) {
          final a = byId[id];
          if (a != null) a.keys = await _liveKeys(a.component, a.action);
        }
        base = baseOf();
        plan = _plan(state, byId, base);
      }
    } on _BusError catch (e) {
      throw RouteError('failed', e.message);
    }

    // Actions to write: the ones touched now and the ones touched before (they get their keys back).
    final changes = <String, List<List<int>>>{};
    for (final id in {...plan.want.keys, ...appliedActions.keys}) {
      final a = byId[id];
      if (a == null) continue;
      final keys = plan.want[id] ?? base[id]!;
      if (!_sameKeys(a.keys, keys)) changes[id] = keys;
    }
    final nextActions = <String, dynamic>{
      for (final e in plan.want.entries)
        if (!_sameKeys(base[e.key]!, e.value)) e.key: {'before': base[e.key], 'set': e.value},
    };

    // Own components: stale ones go, new or changed ones are written.
    final existing = <String>{...appliedCustom.keys};
    try {
      if (Directory(appsDir).existsSync()) {
        for (final f in Directory(appsDir).listSync()) {
          if (isOwnComponent(p.basename(f.path))) existing.add(p.basename(f.path));
        }
      }
    } on FileSystemException {
      // nothing listed
    }
    final stale = existing.where((c) => !plan.customs.containsKey(c)).toList()..sort();
    final freshSet = <String>{
      for (final e in plan.customs.entries)
        if (_readText(p.join(appsDir, e.key)) != _desktopText(e.value) ||
            !_sameKeys((appliedCustom[e.key] as Map?)?['keys'] as List<List<int>>? ?? const [], [
              [e.value.code],
            ]))
          e.key,
    };
    if (live) {
      for (final e in plan.customs.entries) {
        if (freshSet.contains(e.key)) continue;
        final liveKeys = await _liveKeys(e.key, _launchAction);
        if (!_sameKeys(liveKeys, [
          [e.value.code],
        ])) {
          freshSet.add(e.key);
        }
      }
    }
    final fresh = freshSet.toList()..sort();

    if (changes.isEmpty && stale.isEmpty && fresh.isEmpty) {
      // Nothing to do on the desktop; when live, the sidecar may still need to follow (an action
      // the user changed in System Settings since).
      if (live && jsonEncode(appliedActions) != jsonEncode(nextActions)) {
        applied['actions'] = nextActions;
        _saveApplied(applied);
      }
      return;
    }
    if (!live) throw RouteError('unavailable', tr(_msgUnavailable));

    try {
      // 1. Own components that go or change free their keys first.
      for (final c in stale) {
        await _removeOwn(c);
        appliedCustom.remove(c);
        _saveApplied(applied);
      }
      for (final c in fresh) {
        if (!appliedCustom.containsKey(c)) continue;
        await _setKeys(c, _launchAction, const []);
        appliedCustom[c] = {'id': plan.customs[c]!.id, 'keys': <List<int>>[]};
        _saveApplied(applied);
      }
      // 2. Actions that only lose keys first, then the others (a key must be free to move).
      int rank(String id) => changes[id]!.every((k) => byId[id]!.keys.any((c) => _sameKeys([c], [k]))) ? 0 : 1;
      final order = changes.keys.toList()
        ..sort((x, y) {
          final r = rank(x).compareTo(rank(y));
          return r != 0 ? r : x.compareTo(y);
        });
      for (final id in order) {
        final a = byId[id]!;
        final keys = changes[id]!;
        await _setKeys(a.component, a.action, keys);
        final got = await _liveKeys(a.component, a.action);
        final real = [for (final k in keys) if (k.isNotEmpty && k.every((s) => s > 0)) k];
        if (!_sameKeys(got, real)) {
          throw RouteError('failed', trf('KDE did not take the keys for {0}', [a.actionName.isNotEmpty ? a.actionName : a.action]));
        }
        a.keys = got;
        if (nextActions[id] case final rec?) {
          appliedActions[id] = rec;
        } else {
          appliedActions.remove(id);
        }
        _saveApplied(applied);
      }
      applied['actions'] = nextActions;
      _saveApplied(applied);
      // 3. New and changed own components.
      if (fresh.isNotEmpty) {
        Directory(appsDir).createSync(recursive: true);
        for (final c in fresh) {
          final path = p.join(appsDir, c);
          final text = _desktopText(plan.customs[c]!);
          if (FileSystemEntity.isLinkSync(path)) throw RouteError('refused', trf('Refusing symlink: {0}', [path]));
          if (_readText(path) != text) atomicWrite(path, text);
        }
        await _sycoca();
        for (final c in fresh) {
          final o = plan.customs[c]!;
          await _registerOwn(c, o.name, o.code);
          appliedCustom[c] = {
            'id': o.id,
            'keys': [
              [o.code],
            ],
          };
          _saveApplied(applied);
        }
      }
    } on _BusError catch (e) {
      throw RouteError('failed', e.message);
    }
  }

  Future<void> _sycoca() async {
    if (ctx.runner.which('kbuildsycoca6') == null) return;
    await ctx.runner.run(['kbuildsycoca6'], timeout: const Duration(seconds: 30));
  }

  /// Registers an own component's `_launch` key. KDE can drop the key of a service it has not
  /// seen yet, so the key is checked and registered again after a pause.
  Future<void> _registerOwn(String c, String name, int code) async {
    final id = _actionId(c, _launchAction, 'Maprisma Settings', name);
    final keys = _keysArg([
      [code],
    ]);
    for (var attempt = 0;; attempt++) {
      await _root('doRegister', ['as', ..._asArg(id)]);
      await _root('setForeignShortcutKeys', ['asa(ai)', ..._asArg(id), ...keys]);
      final got = await _liveKeys(c, _launchAction);
      if (got.any((k) => k.first == code)) {
        // Active now, not only after the next login: setShortcutKeys with SetPresent | NoAutoloading.
        await _root('setShortcutKeys', ['asa(ai)u', ..._asArg(id), ...keys, '6']);
        return;
      }
      if (attempt >= 3) throw RouteError('failed', trf('KDE did not take the keys for {0}', [name]));
      if (retryPause > Duration.zero) await Future<void>.delayed(retryPause);
    }
  }

  Future<void> _removeOwn(String c) async {
    try {
      await _setKeys(c, _launchAction, const []);
      await _root('unregister', ['ss', c, _launchAction]);
    } on _BusError {
      // not registered (any more): the file still goes
    }
    final path = p.join(appsDir, c);
    if (!FileSystemEntity.isLinkSync(path) && File(path).existsSync()) File(path).deleteSync();
  }

  // --- test / capture ---

  Future<bool> _spawn(List<String> argv) async {
    final exe = ctx.runner.which(argv.first);
    if (exe == null) return false;
    final setsid = ctx.runner.which('setsid');
    try {
      await Process.start(setsid ?? exe, [if (setsid != null) exe, ...argv.skip(1)],
          mode: ProcessStartMode.detached, environment: ctx.environment, includeParentEnvironment: false, workingDirectory: ctx.paths.home);
      return true;
    } on ProcessException {
      return false;
    }
  }

  @override
  Future<void> test(String kind, String value) async {
    switch (kind) {
      case 'command':
        if (!await _spawn(['sh', '-c', value])) throw RouteError('failed', tr('Could not start command'));
      case 'launch':
        final (desktopRef, actionId) = _splitLaunchTarget(value);
        if (actionId != null) {
          final argv = _desktopActionArgv(desktopRef, actionId);
          if (argv != null && await _spawn(argv)) return;
        }
        final id = p.basename(desktopRef);
        final found = _findDesktop(id);
        final path = desktopRef.startsWith('/') ? desktopRef : found;
        if (path != null && ctx.runner.which('kioclient') != null && await _spawn(['kioclient', 'exec', '--', path])) return;
        if (id.endsWith('.desktop') && (!desktopRef.startsWith('/') || found == desktopRef) && found != null && await _spawn(['gtk-launch', '--', id])) return;
        if (path != null && await _spawn(['kioclient', 'exec', '--', path])) return;
        throw RouteError('failed', tr('Could not launch application'));
      case 'native':
        if (!validNative(value)) throw RouteError('bad_params', 'action_value');
        final i = value.indexOf(kdeNativeSep);
        try {
          await _bus(kdeComponentPath(value.substring(0, i)), _componentIface, 'invokeShortcut', ['s', value.substring(i + 1)]);
        } on _BusError catch (e) {
          throw RouteError('unavailable', e.message == _msgNoBusctl ? _msgNoBusctl : tr(_msgUnavailable));
        }
      default:
        throw RouteError('bad_params', 'action_kind');
    }
  }

  static final _componentRe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9 _.+@-]{0,127}$');
  static final _controlRe = RegExp(r'[\x00-\x1f\x7f]');

  @override
  bool validNative(String value) {
    final parts = value.split(kdeNativeSep);
    if (parts.length != 2) return false;
    final comp = parts[0], action = parts[1];
    if (!_componentRe.hasMatch(comp) || comp.trim() != comp || isOwnComponent(comp)) return false;
    return action.isNotEmpty && action.length <= 200 && action.trim() == action && !_controlRe.hasMatch(action);
  }

  @override
  Future<bool> capture(bool enabled) async {
    try {
      await _root('blockGlobalShortcuts', ['b', enabled ? 'true' : 'false']);
      return enabled;
    } on _BusError {
      return false;
    }
  }

  @override
  List<Map<String, String>> builtinActions() => [
        for (final (id, label, category, comp, action) in _builtins)
          {'id': 'kde_$id', 'label': label, 'category': category, 'kind': 'native', 'value': '$comp$kdeNativeSep$action'},
      ];

  /// Ids checked against Plasma 6.8's kglobalshortcutsrc and Spectacle's / KRunner's desktop files.
  static const _builtins = <(String, String, String, String, String)>[
    ('close', 'Close window', 'windows', 'kwin', 'Window Close'),
    ('maximize', 'Maximize window', 'windows', 'kwin', 'Window Maximize'),
    ('minimize', 'Minimize window', 'windows', 'kwin', 'Window Minimize'),
    ('fullscreen', 'Full screen', 'windows', 'kwin', 'Window Fullscreen'),
    ('keep_above', 'Keep window above others', 'windows', 'kwin', 'Window Above Other Windows'),
    ('all_desktops', 'Window on all desktops', 'windows', 'kwin', 'Window On All Desktops'),
    ('center', 'Move window to the center', 'windows', 'kwin', 'Window Move Center'),
    ('tile_left', 'Tile window left', 'windows', 'kwin', 'Window Quick Tile Left'),
    ('tile_right', 'Tile window right', 'windows', 'kwin', 'Window Quick Tile Right'),
    ('window_menu', 'Window menu', 'windows', 'kwin', 'Window Operations Menu'),
    ('kill', 'Kill window', 'windows', 'kwin', 'Kill Window'),
    ('window_next_desktop', 'Window to next desktop', 'windows', 'kwin', 'Window to Next Desktop'),
    ('window_prev_desktop', 'Window to previous desktop', 'windows', 'kwin', 'Window to Previous Desktop'),
    ('focus_left', 'Focus on left window', 'navigation', 'kwin', 'Switch Window Left'),
    ('focus_right', 'Focus on right window', 'navigation', 'kwin', 'Switch Window Right'),
    ('focus_up', 'Focus on above window', 'navigation', 'kwin', 'Switch Window Up'),
    ('focus_down', 'Focus on below window', 'navigation', 'kwin', 'Switch Window Down'),
    ('desktop_next', 'Next desktop', 'navigation', 'kwin', 'Switch to Next Desktop'),
    ('desktop_prev', 'Previous desktop', 'navigation', 'kwin', 'Switch to Previous Desktop'),
    ('walk_windows', 'Walk through windows', 'navigation', 'kwin', 'Walk Through Windows'),
    ('overview', 'Overview', 'navigation', 'kwin', 'Overview'),
    ('expose_all', 'Present windows (all desktops)', 'navigation', 'kwin', 'ExposeAll'),
    ('grid', 'Grid view', 'navigation', 'kwin', 'Grid View'),
    ('show_desktop', 'Peek at desktop', 'navigation', 'kwin', 'Show Desktop'),
    ('launcher', 'Application launcher', 'apps', 'plasmashell', 'activate application launcher'),
    ('krunner', 'KRunner', 'apps', 'org.kde.krunner.desktop', '_launch'),
    ('clipboard', 'Clipboard items at mouse position', 'clipboard', 'plasmashell', 'show-on-mouse-pos'),
    ('screenshot_region', 'Screenshot of a region', 'system', 'org.kde.spectacle.desktop', 'RectangularRegionScreenShot'),
    ('screenshot_full', 'Screenshot of the full screen', 'system', 'org.kde.spectacle.desktop', 'FullScreenScreenShot'),
    ('screenshot_window', 'Screenshot of the active window', 'system', 'org.kde.spectacle.desktop', 'ActiveWindowScreenShot'),
    ('lock', 'Lock screen', 'system', 'ksmserver', 'Lock Session'),
    ('logout', 'Log out', 'system', 'ksmserver', 'Log Out'),
    ('play_pause', 'Play / pause', 'media', 'mediacontrol', 'playpausemedia'),
    ('next_track', 'Next track', 'media', 'mediacontrol', 'nextmedia'),
    ('prev_track', 'Previous track', 'media', 'mediacontrol', 'previousmedia'),
    ('volume_up', 'Volume up', 'media', 'kmix', 'increase_volume'),
    ('volume_down', 'Volume down', 'media', 'kmix', 'decrease_volume'),
    ('mute', 'Mute', 'media', 'kmix', 'mute'),
    ('mic_mute', 'Mute microphone', 'media', 'kmix', 'mic_mute'),
  ];
}
