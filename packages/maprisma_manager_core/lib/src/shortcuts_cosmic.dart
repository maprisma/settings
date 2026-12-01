/// Shortcuts backend for COSMIC: ~/.config/cosmic/com.system76.CosmicSettings.Shortcuts/v1/custom (RON).
///
/// cosmic-comp merges the system's `defaults` with the user's `custom` map key by key (a binding
/// is its modifiers + key; the description does not count) and watches `custom`, so a write is
/// live at once. Maprisma Settings' entries in `custom` carry a description ending in
/// [cosmicOwnTag] (that survives COSMIC Settings rewriting the file); everything else in the file
/// is the user's (Maprisma Launcher's entries, tagged " (Maprisma Launcher)", included) and stays
/// byte for byte. Ours go to the top of the map. A user's entry on the same keys as one of ours
/// is commented out in place behind [cosmicShadowMarker] and comes back exactly as it was when
/// ours goes.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'bar_cosmic.dart' show atomicWrite;
import 'context.dart';
import 'shortcuts.dart' show makeShortcutCombo, modLabels, shellQuote, shortcutComboId, summarizeShortcutAction;
import 'shortcuts_native.dart';
import 'translations.dart';

/// The description suffix that marks an entry of `custom` as written by Maprisma Settings.
const cosmicOwnTag = ' (Maprisma Settings)';

/// The description suffix of Maprisma Launcher's entries (the user's, for us).
const cosmicLauncherTag = ' (Maprisma Launcher)';

/// The comment that keeps a user's entry while one of ours has its keys:
/// `// maprisma-settings-shadowed: <entry as written>`. Variants: `-nl` (a line end was added
/// after it and goes again), `-json` (the entry is a JSON string: it spans lines).
const cosmicShadowMarker = '// maprisma-settings-shadowed';

const _shortcutsDir = 'com.system76.CosmicSettings.Shortcuts/v1';
const _maxFile = 1024 * 1024;

final _nativeRe = RegExp(r'^[A-Z][A-Za-z0-9]{0,47}(?:\([A-Za-z0-9]{1,32}(?:, ?[A-Za-z0-9]{1,32}){0,3}\))?$');
final _shadowRe = RegExp(r'// maprisma-settings-shadowed(-json)?(-nl)?: ([^\n]*)(\n|$)');

// --- RON map reading ---------------------------------------------------------------------------

/// The index after any whitespace and comments (block comments nest, as in RON).
int _ronSkip(String text, int index) {
  while (index < text.length) {
    final c = text.codeUnitAt(index);
    if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
      index++;
    } else if (text.startsWith('//', index)) {
      final end = text.indexOf('\n', index);
      index = end < 0 ? text.length : end + 1;
    } else if (text.startsWith('/*', index)) {
      var depth = 0;
      while (true) {
        if (index >= text.length) throw const FormatException('unterminated comment');
        if (text.startsWith('/*', index)) {
          depth++;
          index += 2;
        } else if (text.startsWith('*/', index)) {
          depth--;
          index += 2;
          if (depth == 0) break;
        } else {
          index++;
        }
      }
    } else {
      break;
    }
  }
  return index;
}

/// The index of the first of [stops] outside strings, comments and brackets.
int _ronFind(String text, int index, String stops) {
  var depth = 0;
  while (index < text.length) {
    final char = text[index];
    if (char == '"') {
      index++;
      while (index < text.length && text[index] != '"') {
        index += text[index] == r'\' ? 2 : 1;
      }
      if (index >= text.length) throw const FormatException('unterminated string');
    } else if (text.startsWith('//', index) || text.startsWith('/*', index)) {
      index = _ronSkip(text, index);
      continue;
    } else if (depth == 0 && stops.contains(char)) {
      return index;
    } else if ('([{'.contains(char)) {
      depth++;
    } else if (')]}'.contains(char)) {
      depth--;
      if (depth < 0) throw const FormatException('unbalanced brackets');
    }
    index++;
  }
  throw const FormatException('unterminated map');
}

String _ronQuote(String text) =>
    '"${text.replaceAll(r'\', r'\\').replaceAll('"', r'\"').replaceAll('\n', r'\n').replaceAll('\t', r'\t')}"';

String _ronUnquote(String text) => text.replaceAllMapped(RegExp(r'\\(.)'), (m) => switch (m[1]) {
      'n' => '\n',
      't' => '\t',
      'r' => '\r',
      _ => m[1]!,
    });

/// One `key: value` of a RON map with the text around it: the file is exactly
/// head + (gap + raw + post)… + tail.
final class _Entry {
  _Entry(this.gap, this.raw, this.post, this.start);

  /// Whitespace and comments before the entry.
  String gap;

  /// `key: value`, as written.
  final String raw;

  /// From the end of [raw] up to and including its comma ('' for a last entry without one).
  final String post;

  /// Offset of [raw] in the parsed text.
  final int start;

  late final int _colon = _ronFind(raw, 0, ':');
  String get keyText => raw.substring(0, _colon);
  String get value => raw.substring(_colon + 1).trim();

  late final Map<String, dynamic>? combo = _bindingCombo(keyText);
  late final String description = () {
    final m = RegExp(r'description:\s*Some\(\s*"((?:[^"\\]|\\.)*)"').firstMatch(keyText);
    return m == null ? '' : _ronUnquote(m[1]!);
  }();
  String? get id => combo == null ? null : shortcutComboId(combo!);
  bool get ours => description.endsWith(cosmicOwnTag);

  bool restored = false;
  bool shadowed = false;
}

final class _RonMap {
  _RonMap(this.head, this.entries, this.tail);
  final String head;
  final List<_Entry> entries;
  String tail;

  String render() => '$head${entries.map((e) => '${e.gap}${e.raw}${e.post}').join()}$tail';

  /// Removes [entry]; a comment in its gap stays where it was.
  void remove(_Entry entry) {
    final index = entries.indexOf(entry);
    entries.removeAt(index);
    if (entry.gap.trim().isEmpty) return;
    if (index < entries.length) {
      entries[index].gap = entry.gap + entries[index].gap;
    } else {
      tail = entry.gap + tail;
    }
  }
}

/// A RON map (`{ k: v, … }`) split into its entries. Throws FormatException for anything else:
/// a file that does not parse is never rewritten.
_RonMap _parseRonMap(String text) {
  final open = _ronSkip(text, 0);
  if (!text.startsWith('{', open)) throw const FormatException('not a RON map');
  final head = text.substring(0, open + 1);
  var position = open + 1;
  final entries = <_Entry>[];
  while (true) {
    final begin = _ronSkip(text, position);
    if (begin >= text.length) throw const FormatException('unterminated map');
    if (text[begin] == '}') {
      if (_ronSkip(text, begin + 1) != text.length) throw const FormatException('text after the map');
      return _RonMap(head, entries, text.substring(position));
    }
    final colon = _ronFind(text, begin, ':');
    final end = _ronFind(text, colon + 1, ':,}');
    if (text[end] == ':') throw const FormatException('missing comma');
    if (text.substring(colon + 1, end).trim().isEmpty) throw const FormatException('entry without a value');
    final raw = text.substring(begin, end).trimRight();
    final rawEnd = begin + raw.length;
    if (text[end] == ',') {
      entries.add(_Entry(text.substring(position, begin), raw, text.substring(rawEnd, end + 1), begin));
      position = end + 1;
    } else {
      entries.add(_Entry(text.substring(position, begin), raw, '', begin));
      position = rawEnd;
      if (text[_ronSkip(text, position)] != '}') throw const FormatException('missing comma');
    }
  }
}

/// Our combo for a COSMIC binding `(modifiers: [Super, Shift], key: "q")`, or null (no key,
/// keycode only, unknown names).
Map<String, dynamic>? _bindingCombo(String binding) {
  final b = binding.trim();
  if (!b.startsWith('(') || !b.endsWith(')')) return null;
  final mods = RegExp(r'modifiers:\s*\[([^\]]*)\]').firstMatch(b);
  final key = RegExp(r'key:\s*"((?:[^"\\]|\\.)*)"').firstMatch(b);
  if (mods == null || key == null) return null;
  final names = [for (final m in mods[1]!.split(',')) if (m.trim().isNotEmpty) m.trim()];
  const known = {'Super': 'SUPER', 'Shift': 'SHIFT', 'Ctrl': 'CTRL', 'Alt': 'ALT'};
  if (names.any((n) => !known.containsKey(n))) return null;
  return makeShortcutCombo([for (final n in names) known[n]], _ronUnquote(key[1]!), allowMouse: true);
}

/// Our key name in COSMIC's (xkb) spelling: letters lower case (Shift is a modifier there).
String cosmicKeyName(String key) => key.length == 1 ? key.toLowerCase() : key;

/// The binding text for [combo] in `custom`.
String cosmicBindingText(Map<String, dynamic> combo, String description) {
  final key = '${combo['key']}';
  if (key.startsWith('code:') || key.startsWith('mouse')) {
    throw RouteError('bad_params', tr('That key cannot be used for a shortcut.'));
  }
  final names = [for (final m in (combo['mods'] as List)) modLabels['$m']!].join(', ');
  return '(modifiers: [$names], key: ${_ronQuote(cosmicKeyName(key))}, description: Some(${_ronQuote(description)}))';
}

/// The command of a `Spawn("…")` action, or null.
String? cosmicSpawned(String action) {
  final m = RegExp(r'^Spawn\(\s*"((?:[^"\\]|\\.)*)"\s*\)$').firstMatch(action.trim());
  return m == null ? null : _ronUnquote(m[1]!);
}

/// Undoes every shadow comment of [text]; the second value holds the offsets (in the new text)
/// where a restored entry begins.
(String, Set<int>) _unshadow(String text) {
  final out = StringBuffer();
  final starts = <int>{};
  var last = 0;
  for (final m in _shadowRe.allMatches(text)) {
    String content;
    if (m[1] != null) {
      try {
        final decoded = jsonDecode(m[3]!);
        if (decoded is! String) continue;
        content = decoded;
      } on FormatException {
        continue; // not one of ours after all: the comment stays
      }
    } else {
      content = m[3]!;
    }
    out.write(text.substring(last, m.start));
    starts.add(out.length);
    out.write(content);
    if (m[2] == null) out.write(m[4]);
    last = m.end;
  }
  out.write(text.substring(last));
  return ('$out', starts);
}

/// The shadow comment for [entry]; [lineEndFollows] tells whether the next text starts a line.
String _shadowText(_Entry entry, bool lineEndFollows) {
  final content = '${entry.raw}${entry.post}';
  final multi = content.contains('\n') || content.contains('\r');
  return '$cosmicShadowMarker${multi ? '-json' : ''}${lineEndFollows ? '' : '-nl'}: '
      '${multi ? jsonEncode(content) : content}${lineEndFollows ? '' : '\n'}';
}

// --- Descriptions --------------------------------------------------------------------------------

const _systemLabels = <String, String>{
  'AppLibrary': 'Open the app library',
  'BrightnessDown': 'Decrease screen brightness',
  'BrightnessUp': 'Increase screen brightness',
  'DisplayToggle': 'Toggle display mode',
  'HomeFolder': 'Open the home folder',
  'InputSourceSwitch': 'Switch input source',
  'KeyboardBrightnessDown': 'Decrease keyboard brightness',
  'KeyboardBrightnessUp': 'Increase keyboard brightness',
  'Launcher': 'Open the launcher',
  'LockScreen': 'Lock screen',
  'LogOut': 'Log out',
  'Mute': 'Mute audio',
  'MuteMic': 'Mute microphone',
  'PlayPause': 'Play / pause',
  'PlayNext': 'Next track',
  'PlayPrev': 'Previous track',
  'PowerOff': 'Power off',
  'ScreenReader': 'Toggle screen reader',
  'Screenshot': 'Take a screenshot',
  'Suspend': 'Suspend',
  'Terminal': 'Open terminal',
  'TouchpadToggle': 'Toggle touchpad',
  'VolumeLower': 'Lower volume',
  'VolumeRaise': 'Raise volume',
  'WebBrowser': 'Open web browser',
  'WindowSwitcher': 'Switch windows',
  'WindowSwitcherPrevious': 'Switch windows backwards',
  'WorkspaceOverview': 'Open the workspace overview',
};

const _plainLabels = <String, String>{
  'Close': 'Close window',
  'Debug': 'Debug overlay',
  'Terminate': 'Quit COSMIC',
  'LastWorkspace': 'Go to last workspace',
  'Maximize': 'Maximize window',
  'Minimize': 'Minimize window',
  'Fullscreen': 'Full screen',
  'MoveToLastWorkspace': 'Move window to last workspace',
  'MoveToNextWorkspace': 'Move window to next workspace',
  'MoveToPreviousWorkspace': 'Move window to previous workspace',
  'SendToLastWorkspace': 'Send window to last workspace',
  'SendToNextWorkspace': 'Send window to next workspace',
  'SendToPreviousWorkspace': 'Send window to previous workspace',
  'NextWorkspace': 'Next workspace',
  'PreviousWorkspace': 'Previous workspace',
  'NextOutput': 'Focus next display',
  'PreviousOutput': 'Focus previous display',
  'MoveToNextOutput': 'Move window to next display',
  'MoveToPreviousOutput': 'Move window to previous display',
  'SendToNextOutput': 'Send window to next display',
  'SendToPreviousOutput': 'Send window to previous display',
  'MigrateWorkspaceToNextOutput': 'Move workspace to next display',
  'MigrateWorkspaceToPreviousOutput': 'Move workspace to previous display',
  'SwapWindow': 'Swap window',
  'ToggleOrientation': 'Toggle orientation',
  'ToggleStacking': 'Toggle window stacking',
  'ToggleSticky': 'Toggle sticky window',
  'ToggleTiling': 'Toggle tiling',
  'ToggleWindowFloating': 'Toggle window floating/tiling',
  'ZoomIn': 'Zoom in',
  'ZoomOut': 'Zoom out',
  'Disable': 'Disabled',
};

String _words(String camel) {
  final spaced = camel.replaceAllMapped(RegExp(r'(?<=[a-z0-9])(?=[A-Z])'), (_) => ' ');
  return spaced.isEmpty ? spaced : spaced[0] + spaced.substring(1).toLowerCase();
}

/// "Opens the launcher" → "Open the launcher".
String _imperative(String doc) {
  final m = RegExp(r'^[A-Z][a-z]+?(?:es|s)\b').firstMatch(doc);
  if (m == null) return doc;
  final verb = m[0]!;
  final base = verb.endsWith('ses') || verb.endsWith('xes') || verb.endsWith('shes')
      ? verb.substring(0, verb.length - 2)
      : verb.substring(0, verb.length - 1);
  return base + doc.substring(m.end);
}

/// Readable English for a COSMIC action (`Focus(Left)` → "Focus on left window").
String cosmicActionLabel(String action, [Map<String, String> systemDocs = const {}]) {
  final a = action.trim();
  final cmd = cosmicSpawned(a);
  if (cmd != null) return summarizeShortcutAction('command', cmd);
  final m = RegExp(r'^([A-Za-z0-9]+)(?:\((.*)\))?$').firstMatch(a);
  if (m == null) return a.length <= 100 ? a : a.substring(0, 100);
  final name = m[1]!, arg = (m[2] ?? '').trim();
  if (arg.isEmpty) return _plainLabels[name] ?? _words(name);
  if (name == 'System') {
    final doc = systemDocs[arg];
    return _systemLabels[arg] ?? (doc != null && doc.isNotEmpty ? _imperative(doc) : _words(arg));
  }
  final dir = arg.toLowerCase();
  String side() => switch (dir) { 'up' => 'above', 'down' => 'below', _ => 'on the $dir' };
  return switch (name) {
    'Focus' => switch (dir) {
        'left' || 'right' => 'Focus on $dir window',
        'up' => 'Focus on above window',
        'down' => 'Focus on below window',
        'in' => 'Focus in',
        'out' => 'Focus out',
        _ => 'Focus $dir',
      },
    'Move' => 'Move window $dir',
    'Workspace' => 'Go to workspace $arg',
    'MoveToWorkspace' => 'Move window to workspace $arg',
    'SendToWorkspace' => 'Send window to workspace $arg',
    'SwitchOutput' => 'Focus display ${side()}',
    'MoveToOutput' => 'Move window to display ${side()}',
    'SendToOutput' => 'Send window to display ${side()}',
    'MigrateWorkspaceToOutput' => 'Move workspace to display ${side()}',
    'Resizing' => switch (dir) { 'outwards' => 'Resize window larger', 'inwards' => 'Resize window smaller', _ => 'Resize window $dir' },
    'Orientation' => 'Orientation $dir',
    _ => '${_words(name)} $dir',
  };
}

// --- Backend -------------------------------------------------------------------------------------

typedef StartDetached = Future<bool> Function(String exe, [List<String> args]);

final class CosmicShortcuts implements NativeShortcuts {
  /// The paths default to the real ones (system files under `ctx.paths.root`, the user's under
  /// `ctx.paths.config`); [startDetached] defaults to a `setsid` start in ctx's environment.
  CosmicShortcuts(
    this.ctx, {
    String? defaultsFile,
    String? systemActionsFile,
    String? customFile,
    String? userSystemActionsFile,
    StartDetached? startDetached,
  })  : defaultsFile = defaultsFile ?? ctx.paths.sys('/usr/share/cosmic/$_shortcutsDir/defaults'),
        systemActionsFile = systemActionsFile ?? ctx.paths.sys('/usr/share/cosmic/$_shortcutsDir/system_actions'),
        customFile = customFile ?? p.join(ctx.paths.config, 'cosmic', _shortcutsDir, 'custom'),
        userSystemActionsFile = userSystemActionsFile ?? p.join(ctx.paths.config, 'cosmic', _shortcutsDir, 'system_actions'),
        _start = startDetached;

  final Ctx ctx;
  final String defaultsFile, systemActionsFile, customFile, userSystemActionsFile;
  final StartDetached? _start;

  @override
  String get id => 'cosmic';

  static RouteError _unreadable(String path, String why) =>
      RouteError('refused', '${tr('Could not read the desktop shortcuts')}: $path ($why)');

  /// Missing: null. Anything else must be a regular file (not a link) of at most 1 MiB.
  static String? _readFile(String path) {
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type == FileSystemEntityType.link) throw RouteError('refused', trf('Refusing symlink: {0}', [path]));
    if (type != FileSystemEntityType.file) throw _unreadable(path, 'not a regular file');
    final f = File(path);
    if (f.lengthSync() > _maxFile) throw _unreadable(path, 'too large');
    return f.readAsStringSync();
  }

  static _RonMap _parse(String text, String path) {
    try {
      return _parseRonMap(text);
    } on FormatException catch (e) {
      throw _unreadable(path, e.message);
    }
  }

  /// The user's file as it would be without our entries: shadowed entries back, ours gone.
  _RonMap _userMap(String text) {
    final (plain, restoredAt) = _unshadow(text);
    final map = _parse(plain, customFile);
    for (final e in map.entries) {
      e.restored = restoredAt.contains(e.start);
    }
    for (final e in [...map.entries]) {
      if (e.ours) map.remove(e);
    }
    // A restored entry whose keys the user bound again meanwhile is superseded.
    final byId = <String, List<_Entry>>{};
    for (final e in map.entries) {
      if (e.id != null) byId.putIfAbsent(e.id!, () => []).add(e);
    }
    for (final group in byId.values) {
      if (group.length > 1 && group.any((e) => !e.restored)) {
        for (final e in group.where((e) => e.restored).toList()) {
          map.remove(e);
        }
      }
    }
    return map;
  }

  /// `{System name: command}` and `{System name: doc comment}` from system_actions (the user's
  /// file overrides the system's, as in cosmic-settings-daemon).
  (Map<String, String>, Map<String, String>) _systemActions() {
    final commands = <String, String>{}, docs = <String, String>{};
    for (final path in [systemActionsFile, userSystemActionsFile]) {
      _RonMap map;
      try {
        final text = _readFile(path);
        if (text == null) continue;
        map = _parseRonMap(text);
      } on Object {
        continue;
      }
      for (final e in map.entries) {
        final name = e.keyText.trim();
        final cmd = RegExp(r'^"((?:[^"\\]|\\.)*)"$').firstMatch(e.value);
        if (!RegExp(r'^[A-Za-z0-9]+$').hasMatch(name) || cmd == null) continue;
        commands[name] = _ronUnquote(cmd[1]!);
        final doc = RegExp(r'^[ \t]*///[ \t]*(.*?)[ \t]*$', multiLine: true).allMatches(e.gap).lastOrNull;
        if (doc != null && doc[1]!.isNotEmpty) docs[name] = doc[1]!;
      }
    }
    return (commands, docs);
  }

  Map<String, dynamic> _item(_Entry e, {required bool user, required Map<String, String> docs, required String file}) {
    final action = e.value;
    final cmd = cosmicSpawned(action);
    final kind = cmd != null ? 'command' : (validNative(action) ? 'native' : 'builtin');
    final value = cmd ?? (kind == 'native' ? action : '');
    var label = user ? 'Custom' : 'COSMIC';
    var desc = e.description;
    if (user && desc.endsWith(cosmicLauncherTag)) {
      label = 'Maprisma Launcher';
      desc = desc.substring(0, desc.length - cosmicLauncherTag.length);
    }
    final summary = cmd != null ? summarizeShortcutAction('command', cmd) : cosmicActionLabel(action, docs);
    return {
      'combo': e.combo,
      'description': desc.trim().isNotEmpty ? desc.trim() : summary,
      'action_kind': kind,
      'action_value': value,
      'summary': summary,
      'file': file,
      'origin': user ? 'user' : 'cosmic',
      'source_label': label,
    };
  }

  @override
  Future<List<Map<String, dynamic>>> read() async {
    final defaultsText = _readFile(defaultsFile);
    if (defaultsText == null) throw _unreadable(defaultsFile, 'missing');
    final defaults = _parse(defaultsText, defaultsFile);
    final (_, docs) = _systemActions();
    final customText = _readFile(customFile);
    final user = customText == null ? null : _userMap(customText);

    final byId = <String, Map<String, dynamic>>{};
    for (final e in defaults.entries) {
      if (e.id == null) continue;
      byId.remove(e.id);
      if (e.value == 'Disable') continue;
      byId[e.id!] = _item(e, user: false, docs: docs, file: defaultsFile);
    }
    for (final e in user?.entries ?? const <_Entry>[]) {
      if (e.id == null) continue;
      byId.remove(e.id);
      if (e.value == 'Disable') continue;
      byId[e.id!] = _item(e, user: true, docs: docs, file: customFile);
    }
    return byId.values.toList();
  }

  /// The RON action for a state entry's action.
  String _actionRon(String kind, String value) {
    switch (kind) {
      case 'command':
        return 'Spawn(${_ronQuote(value)})';
      case 'launch':
        return 'Spawn(${_ronQuote(_launchCommand(value))})';
      case 'native':
        if (!validNative(value)) throw RouteError('bad_params', 'action_value');
        return value.trim();
    }
    throw RouteError('bad_params', 'action_kind');
  }

  /// The command line that starts a `launch` value: a .desktop path or id, or
  /// `<path>.desktop:<action>` for one of its Desktop Actions.
  String _launchCommand(String value) {
    var v = value.trim();
    final m = RegExp(r'^(.*\.desktop):([A-Za-z0-9_.-]+)$').firstMatch(v);
    if (m != null) {
      final exec = _desktopActionExec(m[1]!, m[2]!);
      if (exec == null) throw RouteError('failed', tr('Could not launch application'));
      return exec;
    }
    v = p.basename(v);
    if (v.isEmpty || v.contains(RegExp(r'[\x00-\x1f\x7f]'))) throw RouteError('bad_params', 'action_value');
    return 'gtk-launch -- ${shellQuote(v)}';
  }

  /// `Exec` of `[Desktop Action <action>]` in the .desktop file [path] (field codes removed).
  String? _desktopActionExec(String path, String action) {
    String text;
    try {
      final f = File(path);
      if (!p.isAbsolute(path) || !f.existsSync() || f.lengthSync() > 256 * 1024) return null;
      text = f.readAsStringSync();
    } on FileSystemException {
      return null;
    }
    var inSection = false;
    for (final line in const LineSplitter().convert(text)) {
      final t = line.trim();
      if (t.startsWith('[')) {
        inSection = t == '[Desktop Action $action]';
      } else if (inSection && t.startsWith('Exec=')) {
        final exec = t.substring(5).replaceAll(RegExp(r'\s*%[fFuUdDnNickvm]'), '').replaceAll('%%', '%').trim();
        return exec.isEmpty ? null : exec;
      }
    }
    return null;
  }

  /// Our entries for [state] as (combo id, `binding: action`); the first wins on equal keys
  /// (new shortcuts, then moved ones at their new keys, then the keys they left, then disabled).
  List<(String, String)> _desired(Map<String, dynamic> state) {
    final out = <(String, String)>[];
    final seen = <String>{};
    void add(Map<String, dynamic>? combo, String description, String action) {
      if (combo == null) return;
      final id = shortcutComboId(combo);
      if (!seen.add(id)) return;
      final desc = '${description.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim()}$cosmicOwnTag';
      out.add((id, '${cosmicBindingText(combo, desc)}: $action'));
    }

    List<Map<String, dynamic>> list(String key) =>
        [for (final x in (state[key] as List?) ?? const []) if (x is Map) Map<String, dynamic>.from(x)];
    final custom = list('custom'), overrides = list('overrides'), disabled = list('disabled');
    for (final sc in custom) {
      add(makeShortcutCombo((sc['mods'] as List?) ?? const [], sc['key']), '${sc['description'] ?? ''}',
          _actionRon('${sc['action_kind']}', '${sc['action_value']}'));
    }
    for (final ov in overrides) {
      add(makeShortcutCombo((ov['mods'] as List?) ?? const [], ov['key']), '${ov['description'] ?? ''}',
          _actionRon('${ov['action_kind']}', '${ov['action_value']}'));
    }
    for (final ov in overrides) {
      add(makeShortcutCombo((ov['orig_mods'] as List?) ?? const [], ov['orig_key'], allowMouse: true),
          'Moved: ${ov['description'] ?? ''}', 'Disable');
    }
    for (final dis in disabled) {
      add(makeShortcutCombo((dis['mods'] as List?) ?? const [], dis['key'], allowMouse: true),
          'Disabled: ${dis['description'] ?? ''}', 'Disable');
    }
    return out;
  }

  /// The new text of `custom` for [state], from the file's [text].
  String render(String text, Map<String, dynamic> state) {
    final desired = _desired(state);
    final map = _userMap(text);
    final ids = {for (final d in desired) d.$1};
    for (final e in map.entries) {
      e.shadowed = e.id != null && ids.contains(e.id);
    }
    final out = StringBuffer(map.head);
    for (final d in desired) {
      out.write('\n    ${d.$2},');
    }
    for (var i = 0; i < map.entries.length; i++) {
      final e = map.entries[i];
      out.write(e.gap);
      if (!e.shadowed) {
        out.write('${e.raw}${e.post}');
        continue;
      }
      final next = i + 1 < map.entries.length ? map.entries[i + 1].gap : map.tail;
      out.write(_shadowText(e, next.startsWith('\n') || next.startsWith('\r\n')));
    }
    out.write(map.tail);
    return '$out';
  }

  @override
  Future<void> apply(Map<String, dynamic> state) async {
    if (FileSystemEntity.isLinkSync(customFile)) throw RouteError('refused', trf('Refusing symlink: {0}', [customFile]));
    final text = _readFile(customFile);
    final desired = _desired(state);
    if (text == null && desired.isEmpty) return;
    final base = text ?? '{\n}\n';
    final next = render(base, state);
    // Never write what does not read back: all of ours there, and the user's part unchanged.
    final written = _parse(next, customFile);
    if (written.entries.where((e) => e.ours).length != desired.length ||
        _userMap(next).render() != _userMap(base).render()) {
      throw RouteError('failed', trf('That did not work ({0})', [customFile]));
    }
    if (next == text) return;
    // Keep the file's mode (COSMIC creates it 0600; atomicWrite's temp file follows the umask).
    final oldMode = text == null ? null : File(customFile).statSync().mode & 0x1ff;
    atomicWrite(customFile, next);
    if (oldMode != null && (File(customFile).statSync().mode & 0x1ff) != oldMode) {
      Process.runSync('/usr/bin/chmod', [oldMode.toRadixString(8), customFile], includeParentEnvironment: false);
    }
  }

  Future<void> _spawn(String command) async {
    final sh = ctx.runner.which('sh') ?? '/bin/sh';
    if (!await (_start ?? _startDetached)(sh, ['-c', command])) throw RouteError('failed', tr('Could not start command'));
  }

  Future<bool> _startDetached(String exe, [List<String> args = const []]) async {
    final setsid = ctx.runner.which('setsid');
    try {
      await Process.start(setsid ?? exe, [if (setsid != null) exe, ...args],
          mode: ProcessStartMode.detached,
          environment: ctx.runner.environment,
          includeParentEnvironment: false,
          workingDirectory: ctx.paths.home);
      return true;
    } on ProcessException {
      return false;
    }
  }

  @override
  Future<void> test(String kind, String value) async {
    final v = value.trim();
    if (v.isEmpty) throw RouteError('bad_params', 'action_value');
    switch (kind) {
      case 'command':
        return _spawn(v);
      case 'launch':
        return _spawn(_launchCommand(v));
      case 'native':
        if (!validNative(v)) throw RouteError('bad_params', 'action_value');
        final sys = RegExp(r'^System\(([A-Za-z0-9]+)\)$').firstMatch(v);
        if (sys != null) {
          final (commands, _) = _systemActions();
          final cmd = commands[sys[1]!];
          if (cmd != null && cmd.isNotEmpty) return _spawn(cmd);
        }
        throw RouteError('unavailable', tr('This built-in action can only be tested via its key combination'));
    }
    throw RouteError('bad_params', 'action_kind');
  }

  @override
  bool validNative(String value) {
    final v = value.trim();
    if (!_nativeRe.hasMatch(v)) return false;
    final name = RegExp(r'^[A-Za-z0-9]+').firstMatch(v)![0]!;
    return name != 'Spawn' && name != 'Disable';
  }

  @override
  Future<bool> capture(bool enabled) async => false; // COSMIC has no way to pause its shortcuts.

  @override
  List<Map<String, String>> builtinActions() => [
        for (final (id, category, value) in _builtins)
          {'id': id, 'label': cosmicActionLabel(value), 'category': category, 'kind': 'native', 'value': value},
      ];
}

const _builtins = <(String, String, String)>[
  ('close', 'windows', 'Close'),
  ('fullscreen', 'windows', 'Fullscreen'),
  ('maximize', 'windows', 'Maximize'),
  ('minimize', 'windows', 'Minimize'),
  ('float', 'windows', 'ToggleWindowFloating'),
  ('tiling', 'windows', 'ToggleTiling'),
  ('stacking', 'windows', 'ToggleStacking'),
  ('sticky', 'windows', 'ToggleSticky'),
  ('orientation', 'windows', 'ToggleOrientation'),
  ('swap', 'windows', 'SwapWindow'),
  ('grow', 'windows', 'Resizing(Outwards)'),
  ('shrink', 'windows', 'Resizing(Inwards)'),
  ('move_left', 'windows', 'Move(Left)'),
  ('move_right', 'windows', 'Move(Right)'),
  ('move_up', 'windows', 'Move(Up)'),
  ('move_down', 'windows', 'Move(Down)'),
  ('focus_left', 'navigation', 'Focus(Left)'),
  ('focus_right', 'navigation', 'Focus(Right)'),
  ('focus_up', 'navigation', 'Focus(Up)'),
  ('focus_down', 'navigation', 'Focus(Down)'),
  ('ws_next', 'navigation', 'NextWorkspace'),
  ('ws_prev', 'navigation', 'PreviousWorkspace'),
  ('ws_last', 'navigation', 'LastWorkspace'),
  ('move_ws_next', 'navigation', 'MoveToNextWorkspace'),
  ('move_ws_prev', 'navigation', 'MoveToPreviousWorkspace'),
  ('output_left', 'navigation', 'SwitchOutput(Left)'),
  ('output_right', 'navigation', 'SwitchOutput(Right)'),
  ('switcher', 'navigation', 'System(WindowSwitcher)'),
  ('overview', 'navigation', 'System(WorkspaceOverview)'),
  ('launcher', 'system', 'System(Launcher)'),
  ('lock', 'system', 'System(LockScreen)'),
  ('logout', 'system', 'System(LogOut)'),
  ('suspend', 'system', 'System(Suspend)'),
  ('power', 'system', 'System(PowerOff)'),
  ('screenshot', 'system', 'System(Screenshot)'),
  ('input_source', 'system', 'System(InputSourceSwitch)'),
  ('screen_reader', 'system', 'System(ScreenReader)'),
  ('zoom_in', 'system', 'ZoomIn'),
  ('zoom_out', 'system', 'ZoomOut'),
  ('vol_up', 'media', 'System(VolumeRaise)'),
  ('vol_down', 'media', 'System(VolumeLower)'),
  ('mute', 'media', 'System(Mute)'),
  ('mute_mic', 'media', 'System(MuteMic)'),
  ('play_pause', 'media', 'System(PlayPause)'),
  ('next_track', 'media', 'System(PlayNext)'),
  ('prev_track', 'media', 'System(PlayPrev)'),
  ('bright_up', 'media', 'System(BrightnessUp)'),
  ('bright_down', 'media', 'System(BrightnessDown)'),
  ('app_library', 'apps', 'System(AppLibrary)'),
  ('terminal', 'apps', 'System(Terminal)'),
  ('files', 'apps', 'System(HomeFolder)'),
  ('browser', 'apps', 'System(WebBrowser)'),
];
