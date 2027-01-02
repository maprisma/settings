/// Hyprland / Omarchy shortcuts backend for Maprisma Settings.
///
/// Pure Dart, no Flutter dependency. Reads live compositor bindings via `hyprctl binds`,
/// resolves XKB keycodes via `xkbcli`, enriches entries with Omarchy default binding files
/// and user/plugin Lua files under `~/.config/hypr/`, categorizes shortcuts into subcategories,
/// discovers installed Maprisma apps (via [catalog]), Omarchy plugins, and `.desktop` apps
/// (including `[Desktop Action ...]` entries), checks key conflicts, tests actions directly via
/// Hyprland Lua dispatch, and persists additions, overrides, and disables into
/// `~/.config/maprisma-settings/shortcuts.json` + `~/.config/hypr/maprisma-settings-shortcuts.lua`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import 'bar_cosmic.dart' show atomicWrite, withStateLock;
import 'catalog.dart';
import 'context.dart';
import 'dir_list.dart';
import 'hypr_config.dart' show hyprHookFile;
import 'paths.dart' show appFolder;
import 'run.dart' show isExecutableFile;
import 'shortcuts_native.dart';
import 'translations.dart';

const captureSubmap = 'maprisma-settings-capture';
const captureEscape = 'SUPER + Escape';
const captureLua =
    'hl.define_submap("$captureSubmap", function() hl.bind("$captureEscape", hl.dsp.submap("reset")) end)';

const shortcutsLuaName = 'maprisma-settings-shortcuts.lua';
const hookMarker = '-- maprisma-settings-shortcuts';
const hookLine =
    'pcall(dofile, os.getenv("HOME") .. "/.config/hypr/$shortcutsLuaName") $hookMarker';

/// True when [line] ends with exactly our hook marker (a longer marker sharing its prefix is not ours).
bool hasShortcutsHookMarker(String line) => line.trimRight().endsWith(hookMarker);

/// Omarchy plugin ids that may be passed to omarchy-shell: must start alphanumeric (never an option).
final _pluginIdRe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$');

/// Most `.desktop` files read per applications folder (a folder with thousands of files stays bounded).
const maxDesktopFilesPerDir = 4000;

/// The shortcut action for an app that has no `.desktop` file (an AppImage, a bare program):
/// a bare program path becomes a shell-quoted command (file names are data, never shell code);
/// an Exec command line stays as it is.
(String, String)? syntheticShortcutTarget({String desktopPath = '', String exec = '', String program = ''}) {
  final path = desktopPath.trim();
  if (path.isNotEmpty) return ('launch', path);
  final prog = program.trim();
  final cmd = exec.trim();
  if (prog.isNotEmpty && (cmd.isEmpty || cmd == prog)) return ('command', shellQuote(prog));
  if (cmd.isNotEmpty) return ('command', cmd);
  return null;
}

const modBits = <String, int>{'SHIFT': 1, 'CTRL': 4, 'ALT': 8, 'SUPER': 64};
const modOrder = ['SUPER', 'SHIFT', 'CTRL', 'ALT'];
const modAliases = <String, String>{
  'SUPER': 'SUPER', 'WIN': 'SUPER', 'LOGO': 'SUPER', 'MOD4': 'SUPER', 'META': 'SUPER',
  'SHIFT': 'SHIFT',
  'CTRL': 'CTRL', 'CONTROL': 'CTRL',
  'ALT': 'ALT', 'MOD1': 'ALT',
};
const modLabels = <String, String>{'SUPER': 'Super', 'SHIFT': 'Shift', 'CTRL': 'Ctrl', 'ALT': 'Alt'};

const shortcutCategories = [
  'custom',
  'apps',
  'navigation',
  'windows',
  'system',
  'media',
  'clipboard',
  'originals',
  'disabled',
];

const editableShortcutCategories = [
  'custom',
  'apps',
  'navigation',
  'windows',
  'system',
  'media',
  'clipboard',
];

const _settingsManagerPages = <(String, String)>[
  ('systemApps', 'Apps'),
  ('apps', 'Maprisma Apps'),
  ('shortcuts', 'Shortcuts'),
  ('network', 'Network & Wireless'),
  ('bluetooth', 'Bluetooth'),
  ('appearance', 'Appearance'),
  ('theme', 'Theme'),
  ('wallpaper', 'Wallpaper'),
  ('overview', 'Overview'),
  ('presets', 'Presets'),
  ('bar', 'Bar'),
  ('displays', 'Displays'),
  ('sound', 'Sound'),
  ('notifications', 'Notifications'),
  ('ai', 'AI'),
  ('voice', 'Voice'),
  ('power', 'Power'),
  ('optimize', 'Optimize'),
  ('input', 'Input devices'),
  ('applications', 'Applications'),
  ('time', 'Time & Language'),
  ('settings', 'Settings'),
];

const _fallbackKeycodes = <String, String>{
  '10': '1', '11': '2', '12': '3', '13': '4', '14': '5',
  '15': '6', '16': '7', '17': '8', '18': '9', '19': '0',
  '20': '-', '21': '=', '34': '[', '35': ']', '49': '`',
  '59': ',', '60': '.', '61': '/',
};

const _mouseLabels = <String, String>{
  'mouse:272': 'Left Mouse',
  'mouse:273': 'Right Mouse',
  'mouse:274': 'Middle Mouse',
  'mouse_down': 'Scroll Down',
  'mouse_up': 'Scroll Up',
};

const _prettyKeys = <String, String>{
  'RETURN': 'Enter', 'KP_ENTER': 'Enter', 'SPACE': 'Space', 'ESCAPE': 'Esc',
  'BACKSPACE': 'Backspace', 'TAB': 'Tab', 'ISO_LEFT_TAB': 'Tab', 'DELETE': 'Delete',
  'HOME': 'Home', 'END': 'End', 'PRIOR': 'PageUp', 'NEXT': 'PageDown',
  'PAGE_UP': 'PageUp', 'PAGE_DOWN': 'PageDown', 'PRINT': 'Print',
  'LEFT': 'Left', 'RIGHT': 'Right', 'UP': 'Up', 'DOWN': 'Down',
  'COMMA': ',', 'PERIOD': '.', 'SLASH': '/', 'MINUS': '-', 'EQUAL': '=',
  'SEMICOLON': ';', 'APOSTROPHE': "'", 'GRAVE': '`', 'BRACKETLEFT': '[', 'BRACKETRIGHT': ']',
  'XF86AUDIORAISEVOLUME': 'Vol+', 'XF86AUDIOLOWERVOLUME': 'Vol-',
  'XF86AUDIOMUTE': 'Mute', 'XF86AUDIOMICMUTE': 'Mic Mute',
  'XF86AUDIOPLAY': 'Play', 'XF86AUDIOPAUSE': 'Pause',
  'XF86AUDIONEXT': 'Next', 'XF86AUDIOPREV': 'Prev',
  'XF86MONBRIGHTNESSUP': 'Bright+', 'XF86MONBRIGHTNESSDOWN': 'Bright-',
  'XF86KBDBRIGHTNESSUP': 'Kbd+', 'XF86KBDBRIGHTNESSDOWN': 'Kbd-',
  'XF86KBDLIGHTONOFF': 'Kbd Light', 'XF86CALCULATOR': 'Calc',
  'XF86DISPLAY': 'Display', 'XF86POWEROFF': 'Power', 'XF86EJECT': 'Eject',
  'XF86TOUCHPADTOGGLE': 'Touchpad', 'XF86TOUCHPADON': 'Touchpad On', 'XF86TOUCHPADOFF': 'Touchpad Off',
};

const _printedSyms = <String, String>{
  'GRAVE': '~', 'DEAD_GRAVE': '~', 'ASCIICIRCUM': '^', 'DEAD_CIRCUMFLEX': '^',
  'ONEHALF': '½', 'SECTION': '§', 'TWOSUPERIOR': '²', 'MASCULINE': 'º',
  'BAR': '|', 'PLUS': '+', 'ASTERISK': '*', 'PARENRIGHT': ')',
  'DEAD_ACUTE': '´', 'EXCLAMDOWN': '¡', 'GUILLEMOTLEFT': '«', 'SSHARP': 'ß',
  'IGRAVE': 'Ì', 'UDIAERESIS': 'Ü', 'OACUTE': 'Ó', 'EXCLAM': '!',
  'MINUS': '-', 'EQUAL': '=', 'COMMA': ',', 'PERIOD': '.', 'SLASH': '/',
  'BRACKETLEFT': '[', 'BRACKETRIGHT': ']', 'SEMICOLON': ';', 'APOSTROPHE': "'",
};

final _keyRe = RegExp(r'^(?:code:\d{1,3}|mouse:\d{1,3}|mouse_(?:up|down)|[A-Za-z0-9_]{1,32})$');
final _editableKeyRe = RegExp(r'^(?:code:\d{1,3}|[A-Za-z0-9_]{1,32})$');
final _idRe = RegExp(r'^[A-Za-z0-9_.-]{1,64}$');
final _ctrlRe = RegExp(r'[\x00-\x1f\x7f]');
final _quotedStringRe = RegExp(r'''"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*' '''.trim());

// Strict bounded grammar for Omarchy / Hyprland Lua action expressions:
// - quoted string without control chars or unescaped quotes/backslashes
// - number or boolean literal
// - single flat { key = prim, ... } table (no nested tables/calls)
const _luaSafeStr = r'"(?:[^"\\\x00-\x1f\x7f]|\\["\\]){0,200}"';
const _luaSafePrim = r'(?:' + _luaSafeStr + r'|-?\d{1,10}(?:\.\d{1,6})?|true|false)';
const _luaSafeFlatTable =
    r'\{\s*(?:[A-Za-z_][A-Za-z0-9_]{0,39}\s*=\s*' +
    _luaSafePrim +
    r'(?:\s*,\s*[A-Za-z_][A-Za-z0-9_]{0,39}\s*=\s*' +
    _luaSafePrim +
    r'){0,15}\s*,?\s*)?\}';
const _luaSafeCallArgs =
    r'\s*(?:|' +
    _luaSafeFlatTable +
    r'|' +
    _luaSafePrim +
    r'(?:\s*,\s*' +
    _luaSafePrim +
    r'){0,7})\s*';

final _safeOmarchyExprs = <RegExp>[
  RegExp(r'^hl\.dsp\.[A-Za-z_][A-Za-z0-9_]{0,31}(?:\.[A-Za-z_][A-Za-z0-9_]{0,31}){0,4}\(' + _luaSafeCallArgs + r'\)$'),
  RegExp(r'^o\.workspaces\.[A-Za-z_][A-Za-z0-9_]{0,39}\(' + _luaSafeCallArgs + r'\)$'),
  RegExp(r'^o\.launch_terminal\(\s*\)$'),
  RegExp(r'^o\.universal_paste$'),
  RegExp(
    r'^\{\s*(?:omarchy|menu|panel|ipc|audio|brightness|panel_at|tui|webapp|launch)\s*='
    r'\s*"(?:[^"\\\x00-\x1f\x7f]|\\["\\]){1,300}"(?:\s*,\s*focus\s*=\s*(?:true|false|"(?:[^"\\\x00-\x1f\x7f]|\\["\\]){1,120}"))?\s*\}$',
  ),
];

const _forbiddenExprTokens = ['os.', 'io.', 'dofile', 'loadfile', 'load(', 'require', ';', '\n', '\r', '--', '..', '[', ']'];
final _forbiddenExprIdentRe = RegExp(
  r'\b(?:_G|debug|function|loadstring|pcall|xpcall|rawget|rawset|getfenv|setfenv)\b',
  caseSensitive: false,
);

// `o.bind("KEYS", "Description", action)` (Omarchy) and `hl.bind("KEYS", action, { description = … })`
// (plain Hyprland Lua): the quoted description in second place is optional. The key string must
// be a whole literal (not `"SUPER + " .. dir`; parseHelperLuaBindings handles those).
final _bindRe = RegExp(r'\b(o\.(?:re)?bind(?:_toggle|_hold)?|hl\.bind)\(\s*"([^"]+)"\s*,\s*(?:(?:"([^"]*)"|nil)\s*,\s*)?(.*)');
final _bindConcatRe = RegExp(
  r'\b(o\.(?:re)?bind(?:_toggle)?)\(\s*"([^"]+)"\s*\.\.\s*([A-Za-z0-9_.("' "'" r')]+)\s*,\s*"([^"]*)"\s*,\s*(.*)',
);
final _unbindRe = RegExp(r'\bhl\.unbind\(\s*"([^"]+)"\s*\)');

const _appKeywords = [
  'terminal', 'browser', 'file manager', 'editor', 'calculator', 'obsidian',
  'omawrite', 'passwords', 'docker', 'music', 'tmux', 'herdr', 'spotify',
  'signal', 'chatgpt', 'grok', 'calendar', 'email', 'youtube', 'whatsapp',
  'google ', 'x post', 'activity', 'deepseek', 'qwen', 'bilibili', 'amap',
  'weibo', 'app manager', 'launcher', 'maprisma',
];
const _navKeywords = ['workspace', 'focus ', 'scratchpad', 'quake console', 'group', 'monitor', 'cycle to', 'reveal active'];
const _winKeywords = [
  'window', 'full screen', 'fullscreen', 'full width', 'floating', 'tiling',
  'split', 'pseudo', 'pop ', 'resize', 'expand ', 'shrink ', 'swap ',
  'layout', 'gaps', 'transparency', 'aspect', 'minimize',
];
const _mediaKeywords = [
  'screenshot', 'screenrecord', 'color picker', 'ocr', 'webcam', 'transcode',
  'volume', 'mute', 'brightness', 'track', 'play', 'pause', 'eject',
  'media', 'audio output', 'touchpad', 'microphone',
];
const _clipKeywords = [
  'clipboard', 'universal copy', 'universal paste', 'universal cut',
  'select all', 'emoji', 'dictation', 'input language', 'direct input',
];
const _sysKeywords = [
  'menu', 'keybindings', 'lock', 'bar', 'notification', 'reminder', 'panel',
  'theme', 'background', 'zoom', 'share', 'weather', 'battery', 'show time',
  'display', 'audio', 'bluetooth', 'network', 'power', 'agents', 'agent',
  'world clock', 'calendar', 'idle', 'hdr', 'settings', 'sleep', 'session', 'maprisma-shell',
];

const builtinShortcutActions = <Map<String, String>>[
  {'id': 'close', 'label': 'Close window', 'category': 'windows', 'kind': 'omarchy_expr', 'value': 'hl.dsp.window.close()'},
  {'id': 'close_all', 'label': 'Close all windows', 'category': 'windows', 'kind': 'command', 'value': 'omarchy-hyprland-window-close-all'},
  {'id': 'fullscreen', 'label': 'Full screen', 'category': 'windows', 'kind': 'omarchy_expr', 'value': 'hl.dsp.window.fullscreen({ mode = "fullscreen" })'},
  {'id': 'fullwidth', 'label': 'Full width', 'category': 'windows', 'kind': 'omarchy_expr', 'value': 'hl.dsp.window.fullscreen({ mode = "maximized" })'},
  {'id': 'float', 'label': 'Toggle window floating/tiling', 'category': 'windows', 'kind': 'omarchy_expr', 'value': 'hl.dsp.window.float({ action = "toggle" })'},
  {'id': 'split', 'label': 'Toggle window split', 'category': 'windows', 'kind': 'omarchy_expr', 'value': 'hl.dsp.layout("togglesplit")'},
  {'id': 'pseudo', 'label': 'Pseudo window', 'category': 'windows', 'kind': 'omarchy_expr', 'value': 'hl.dsp.window.pseudo()'},
  {'id': 'focus_left', 'label': 'Focus on left window', 'category': 'navigation', 'kind': 'omarchy_expr', 'value': 'hl.dsp.focus({ direction = "l" })'},
  {'id': 'focus_right', 'label': 'Focus on right window', 'category': 'navigation', 'kind': 'omarchy_expr', 'value': 'hl.dsp.focus({ direction = "r" })'},
  {'id': 'focus_up', 'label': 'Focus on above window', 'category': 'navigation', 'kind': 'omarchy_expr', 'value': 'hl.dsp.focus({ direction = "u" })'},
  {'id': 'focus_down', 'label': 'Focus on below window', 'category': 'navigation', 'kind': 'omarchy_expr', 'value': 'hl.dsp.focus({ direction = "d" })'},
  {'id': 'ws_next', 'label': 'Next workspace', 'category': 'navigation', 'kind': 'omarchy_expr', 'value': 'hl.dsp.focus({ workspace = "m+1" })'},
  {'id': 'ws_prev', 'label': 'Previous workspace', 'category': 'navigation', 'kind': 'omarchy_expr', 'value': 'hl.dsp.focus({ workspace = "m-1" })'},
  {'id': 'ws_former', 'label': 'Former workspace', 'category': 'navigation', 'kind': 'omarchy_expr', 'value': 'hl.dsp.focus({ workspace = "previous_per_monitor" })'},
  {'id': 'scratchpad', 'label': 'Toggle scratchpad', 'category': 'navigation', 'kind': 'omarchy_expr', 'value': 'hl.dsp.workspace.toggle_special("scratchpad")'},
  {'id': 'menu_root', 'label': 'Omarchy menu', 'category': 'system', 'kind': 'omarchy_expr', 'value': '{ menu = "root" }'},
  {'id': 'menu_system', 'label': 'System menu', 'category': 'system', 'kind': 'omarchy_expr', 'value': '{ menu = "system" }'},
  {'id': 'menu_theme', 'label': 'Theme menu', 'category': 'system', 'kind': 'omarchy_expr', 'value': '{ menu = "theme" }'},
  {'id': 'toggle_bar', 'label': 'Toggle top bar', 'category': 'system', 'kind': 'command', 'value': 'omarchy-toggle-bar'},
  {'id': 'lock', 'label': 'Lock system', 'category': 'system', 'kind': 'command', 'value': 'omarchy-system-lock'},
  {'id': 'screenshot', 'label': 'Screenshot', 'category': 'media', 'kind': 'command', 'value': 'omarchy-capture-screenshot'},
  {'id': 'screenrecord', 'label': 'Screenrecording', 'category': 'media', 'kind': 'command', 'value': 'omarchy-capture-screenrecording'},
  {'id': 'colorpicker', 'label': 'Color picker', 'category': 'media', 'kind': 'command', 'value': 'pkill hyprpicker || hyprpicker -a'},
  {'id': 'clipboard', 'label': 'Clipboard manager', 'category': 'clipboard', 'kind': 'omarchy_expr', 'value': '{ panel = "omarchy.clipboard" }'},
  {'id': 'emojis', 'label': 'Emojis', 'category': 'clipboard', 'kind': 'omarchy_expr', 'value': '{ panel = "omarchy.emojis" }'},
  {'id': 'terminal', 'label': 'Terminal', 'category': 'apps', 'kind': 'omarchy_expr', 'value': 'o.launch_terminal()'},
  {'id': 'browser', 'label': 'Browser', 'category': 'apps', 'kind': 'omarchy_expr', 'value': '{ omarchy = "browser" }'},
  {'id': 'files', 'label': 'File manager', 'category': 'apps', 'kind': 'omarchy_expr', 'value': '{ omarchy = "files" }'},
];

/// Validate a persisted [width, height] pair for the shortcut dialog.
List<int>? shortcutDialogSize(Object? value) {
  if (value is! List || value.length != 2) return null;
  final w = value[0], h = value[1];
  if (w is! int || h is! int) return null;
  return [w.clamp(460, 1600), h.clamp(420, 1200)];
}

// --- Combo utilities ---------------------------------------------------------------------------

String? cleanShortcutKey(Object? key, {bool allowMouse = false}) {
  final text = '${key ?? ''}'.trim();
  final rx = allowMouse ? _keyRe : _editableKeyRe;
  if (text.isEmpty || !rx.hasMatch(text)) return null;
  if (text.length == 1 && RegExp(r'^[A-Za-z]$').hasMatch(text)) return text.toUpperCase();
  return text;
}

Map<String, dynamic>? makeShortcutCombo(Iterable<Object?> mods, Object? key, {Object? then, bool allowMouse = false}) {
  final cleaned = cleanShortcutKey(key, allowMouse: allowMouse);
  if (cleaned == null) return null;
  final modSet = <String>{};
  for (final m in mods) {
    final alias = modAliases['$m'.trim().toUpperCase()];
    if (alias != null) modSet.add(alias);
  }
  final combo = <String, dynamic>{
    'mods': [for (final m in modOrder) if (modSet.contains(m)) m],
    'key': cleaned,
  };
  if (then != null && '$then'.trim().isNotEmpty) {
    final cleanThen = cleanShortcutKey(then);
    if (cleanThen == null) return null;
    combo['then'] = cleanThen;
  }
  return combo;
}

Map<String, dynamic> shortcutLeader(Map<String, dynamic> combo) => {
  'mods': List<String>.from((combo['mods'] as List?) ?? const []),
  'key': '${combo['key']}',
};

Map<String, dynamic>? parseShortcutCombo(Object? raw, {bool allowMouse = false}) {
  var text = '${raw ?? ''}'.trim();
  if (text.isEmpty) return null;
  String? thenPart;
  if (text.contains(',') && !text.toLowerCase().endsWith('comma')) {
    final idx = text.indexOf(',');
    final left = text.substring(0, idx).trim();
    final right = text.substring(idx + 1).trim();
    if (left.isNotEmpty && right.isNotEmpty && !right.contains('+')) {
      text = left;
      thenPart = right;
    }
  }
  final parts = [for (final part in text.split('+')) if (part.trim().isNotEmpty) part.trim()];
  if (parts.isEmpty) return null;
  final mods = <String>[];
  for (var i = 0; i < parts.length - 1; i++) {
    for (final sub in parts[i].split(RegExp(r'\s+'))) {
      if (sub.isEmpty) continue;
      final alias = modAliases[sub.toUpperCase()];
      if (alias == null) return null;
      mods.add(alias);
    }
  }
  return makeShortcutCombo(mods, parts.last, then: thenPart, allowMouse: allowMouse);
}

int shortcutModMask(Map<String, dynamic> combo) {
  var mask = 0;
  for (final m in (combo['mods'] as List?) ?? const []) {
    mask += modBits['$m'] ?? 0;
  }
  return mask;
}

List<String> modsFromMask(int mask) => [for (final m in modOrder) if ((mask & (modBits[m] ?? 0)) != 0) m];

String shortcutComboId(Map<String, dynamic> combo) {
  final key = '${combo['key'] ?? ''}'.toLowerCase();
  final then = '${combo['then'] ?? ''}'.toLowerCase();
  return '${shortcutModMask(combo)}|$key|$then';
}

bool shortcutsCollide(Map<String, dynamic> a, Map<String, dynamic> b) {
  if (shortcutComboId(a) == shortcutComboId(b)) return true;
  final aSeq = (a['then'] as String?)?.isNotEmpty == true;
  final bSeq = (b['then'] as String?)?.isNotEmpty == true;
  return aSeq != bSeq && shortcutComboId(shortcutLeader(a)) == shortcutComboId(shortcutLeader(b));
}

String shortcutComboString(Map<String, dynamic> combo) => [
  for (final m in (combo['mods'] as List?) ?? const []) '$m',
  '${combo['key']}',
].join(' + ');

String shortcutKeyLabel(String key, [Map<String, String>? keycodeMap]) {
  if (_mouseLabels.containsKey(key)) return _mouseLabels[key]!;
  if (key.toLowerCase().startsWith('code:')) {
    final num = key.substring(5);
    return keycodeMap?[num] ?? _fallbackKeycodes[num] ?? key;
  }
  final upper = key.toUpperCase();
  if (_prettyKeys.containsKey(upper)) return _prettyKeys[upper]!;
  return key.length == 1 ? key.toUpperCase() : key;
}

String shortcutComboLabel(Map<String, dynamic> combo, [Map<String, String>? keycodeMap]) {
  final head = [
    for (final m in (combo['mods'] as List?) ?? const []) modLabels['$m'] ?? '$m',
    shortcutKeyLabel('${combo['key']}', keycodeMap),
  ].join(' + ');
  final then = combo['then'] as String?;
  return (then != null && then.isNotEmpty) ? '$head, ${shortcutKeyLabel(then, keycodeMap)}' : head;
}

bool isMouseShortcut(Map<String, dynamic> combo) => '${combo['key'] ?? ''}'.toLowerCase().startsWith('mouse');

bool isSafeOmarchyExpr(Object? expr) {
  if (expr is! String) return false;
  final text = expr.trim();
  if (text.isEmpty || text.length > 360 || _ctrlRe.hasMatch(text)) {
    return false;
  }
  final unquoted = text.replaceAll(_quotedStringRe, '""');
  final unquotedLower = unquoted.toLowerCase();
  if (_forbiddenExprTokens.any(unquotedLower.contains)) return false;
  if (_forbiddenExprIdentRe.hasMatch(unquoted)) return false;
  // Reject unbalanced or nested parentheses outside quoted strings.
  var depth = 0;
  var opens = 0;
  for (var i = 0; i < unquoted.length; i++) {
    final ch = unquoted[i];
    if (ch == '(') {
      depth++;
      opens++;
      if (depth > 1 || opens > 1) return false;
    } else if (ch == ')') {
      depth--;
      if (depth < 0) return false;
    }
  }
  if (depth != 0) return false;
  if (!_safeOmarchyExprs.any((rx) => rx.hasMatch(text))) return false;
  if (text.startsWith('{')) {
    // Omarchy's command_from (helpers.lua) pastes some values into a shell command unquoted
    // (`omarchy-launch-` .. omarchy): every value must fit its key's own grammar.
    final t = omarchyTableAction(text);
    if (t == null || !_omarchyTableValueOk(t.$1, t.$2)) return false;
    final focus = t.$3;
    if (focus != null && focus.isEmpty) return false;
  }
  return true;
}

final _omarchyTableRe = RegExp(
  r'^\{\s*(omarchy|menu|panel|ipc|audio|brightness|panel_at|tui|webapp|launch)\s*=\s*"((?:[^"\\]|\\["\\])*)"'
  r'(?:\s*,\s*focus\s*=\s*(?:(true|false)|"((?:[^"\\]|\\["\\])*)"))?\s*\}$',
);

String _unescapeLuaDq(String v) => v.replaceAllMapped(RegExp(r'\\(["\\])'), (m) => m.group(1)!);

/// `{ key = "value"[, focus = …] }` → (key, unescaped value, focus or null); null when not that shape.
(String, String, String?)? omarchyTableAction(String expr) {
  final m = _omarchyTableRe.firstMatch(expr.trim());
  if (m == null) return null;
  final focus = m.group(3) ?? (m.group(4) == null ? null : _unescapeLuaDq(m.group(4)!));
  return (m.group(1)!, _unescapeLuaDq(m.group(2)!), focus);
}

final _omarchyNameRe = RegExp(r'^[a-z0-9][a-z0-9-]{0,63}(?: --?[a-z0-9][a-z0-9=-]{0,63}){0,4}$');
final _menuNameRe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');
// every segment starts alphanumeric: `omarchy-shell <target> <fn>` must never see an option (`-q`)
final _ipcRe = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,63}(?:\.[A-Za-z0-9][A-Za-z0-9_-]{0,63}){1,4}$');
final _panelAtRe = RegExp(r'^(?:left|center|right):[0-9]{1,3}$');
final _audioRe = RegExp(r'^[a-z][a-z-]{0,31}$');

bool _omarchyTableValueOk(String key, String v) => switch (key) {
      'omarchy' => _omarchyNameRe.hasMatch(v),
      'menu' => _menuNameRe.hasMatch(v),
      'panel' => _pluginIdRe.hasMatch(v),
      'ipc' => _ipcRe.hasMatch(v),
      'panel_at' => _panelAtRe.hasMatch(v),
      'audio' => _audioRe.hasMatch(v),
      'brightness' => v == 'raise' || v == 'lower',
      // shell-quoted by Omarchy (tui, webapp); `launch` is a command line by Omarchy's design
      // (o.launch = "uwsm-app -- " .. command): the user's own command, like the 'command' kind.
      'tui' || 'webapp' || 'launch' => v.isNotEmpty,
      _ => false,
    };

/// Indices of active (non-disabled) shortcut entries in [items] whose key combo collides
/// with at least one other active entry (exact match or two-step leader/chord conflict).
Set<int> findShortcutConflictIndices(List<Map<String, dynamic>> items) {
  final conflicts = <int>{};
  final active = <(int, Map<String, dynamic>)>[];
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    if (it['entry_type'] == 'disabled') continue;
    final combo = it['combo'];
    if (combo is Map) active.add((i, Map<String, dynamic>.from(combo)));
  }
  for (var a = 0; a < active.length; a++) {
    for (var b = a + 1; b < active.length; b++) {
      if (shortcutsCollide(active[a].$2, active[b].$2)) {
        conflicts.add(active[a].$1);
        conflicts.add(active[b].$1);
      }
    }
  }
  return conflicts;
}

/// Formats active (non-disabled) shortcuts as a Markdown table cheat sheet,
/// ordered by category and description.
String formatMarkdownCheatSheet(
  List<Map<String, dynamic>> items, {
  Map<String, String>? keycodeMap,
  String? title,
  String Function(String category)? categoryTitle,
}) {
  String escCell(String s) => s
      .replaceAll(_ctrlRe, ' ')
      .replaceAll('|', r'\|')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  final active = <Map<String, dynamic>>[
    for (final it in items)
      if (it['entry_type'] != 'disabled' && it['combo'] is Map) it,
  ];
  final catRank = <String, int>{
    for (var i = 0; i < shortcutCategories.length; i++) shortcutCategories[i]: i,
  };
  active.sort((a, b) {
    final ca = catRank['${a['category'] ?? 'originals'}'] ?? shortcutCategories.length;
    final cb = catRank['${b['category'] ?? 'originals'}'] ?? shortcutCategories.length;
    if (ca != cb) return ca.compareTo(cb);
    return '${a['description'] ?? ''}'.toLowerCase().compareTo('${b['description'] ?? ''}'.toLowerCase());
  });

  final buf = StringBuffer();
  final heading = (title ?? tr('Keyboard Shortcuts')).trim();
  if (heading.isNotEmpty) {
    buf.writeln('# $heading');
    buf.writeln();
  }
  buf.writeln('| ${escCell(tr('Category'))} | ${escCell(tr('Shortcut'))} | ${escCell(tr('Description'))} | ${escCell(tr('Action'))} |');
  buf.writeln('| --- | --- | --- | --- |');
  for (final it in active) {
    final cat = '${it['category'] ?? 'originals'}';
    final catLabel = escCell(categoryTitle != null ? categoryTitle(cat) : cat);
    final combo = Map<String, dynamic>.from(it['combo'] as Map);
    final keyLabel = escCell(shortcutComboLabel(combo, keycodeMap));
    final desc = escCell('${it['description'] ?? ''}');
    final rawAction = '${it['summary'] ?? ''}'.trim().isNotEmpty
        ? '${it['summary']}'
        : '${it['action_value'] ?? ''}';
    final action = escCell(rawAction).replaceAll('`', "'");
    final keyCell = keyLabel.isEmpty ? '' : '`${keyLabel.replaceAll('`', "'")}`';
    final actionCell = action.isEmpty ? '' : '`$action`';
    buf.writeln('| $catLabel | $keyCell | $desc | $actionCell |');
  }
  return buf.toString();
}

String _cleanText(Object? value, {int limit = 120}) {
  if (value is! String) return '';
  final cleaned = value.replaceAll(_ctrlRe, ' ').split(RegExp(r'\s+')).where((s) => s.isNotEmpty).join(' ');
  return cleaned.length <= limit ? cleaned : cleaned.substring(0, limit);
}

String _cleanCmd(Object? value, {int limit = 512}) {
  if (value is! String) return '';
  // \x1f stays: it separates component and action in a KDE `native` value (kdeNativeSep).
  final cleaned = value.replaceAll(RegExp(r'[\x00-\x1e\x7f]'), '').trim();
  return cleaned.length <= limit ? cleaned : cleaned.substring(0, limit);
}

String escapeLuaString(String value) {
  final cleaned = value.replaceAll(_ctrlRe, '');
  final escaped = cleaned.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
  return '"$escaped"';
}

String luaComment(String text) => '-- ${text.replaceAll(_ctrlRe, ' ')}';

String shellQuote(String arg) => "'${arg.replaceAll("'", r"'\''")}'";

String summarizeShortcutAction(String kind, String value) {
  final text = value.trim();
  if (text.isEmpty) return '';
  if (kind == 'launch') {
    final base = text.split(':').first;
    return p.basenameWithoutExtension(base);
  }
  if (kind == 'command') {
    final stripped = text.replaceFirst(RegExp(r'^(?:uwsm-app|uwsm app)\s+--\s+'), '');
    return stripped.length <= 100 ? stripped : stripped.substring(0, 100);
  }
  if (kind == 'omarchy_expr') {
    final m = RegExp(r'(?:omarchy|menu|panel|ipc|audio|brightness|panel_at|tui|webapp|launch)\s*=\s*"([^"]+)"').firstMatch(text);
    if (m != null) return m.group(1)!;
    if (text == 'o.launch_terminal()') return 'omarchy-launch-terminal';
    if (text == 'o.universal_paste') return 'universal paste';
    if (text.startsWith('hl.dsp.')) return text.substring(7);
    if (text.startsWith('o.workspaces.')) return text.substring(2);
  }
  return text.length <= 100 ? text : text.substring(0, 100);
}

String categorizeShortcut(Map<String, dynamic> entry) {
  final explicit = entry['category'];
  if (explicit is String && editableShortcutCategories.contains(explicit)) return explicit;
  final origin = '${entry['origin'] ?? ''}';
  final file = '${entry['file'] ?? ''}'.toLowerCase();
  final desc = '${entry['description'] ?? ''}'.toLowerCase();
  final actionVal = '${entry['action_value'] ?? ''}'.toLowerCase();
  final actionKind = '${entry['action_kind'] ?? ''}';

  if (origin == 'maprisma_settings' && entry['entry_type'] == 'custom') {
    if (actionKind == 'launch' || actionVal.contains('launch') || actionVal.contains('webapp')) return 'apps';
    return 'custom';
  }
  if (origin == 'app_manager') {
    return desc.contains('clipboard') ? 'clipboard' : 'apps';
  }
  if (file == 'applications.lua' || file == 'global.lua' || file == 'cn.lua') return 'apps';
  if (file == 'media.lua') return 'media';
  if (file == 'clipboard.lua' || file == 'dictation.lua' || file == 'input-method.lua') return 'clipboard';

  if (origin == 'user') {
    if (actionVal.contains('{ launch') || actionVal.contains('gtk-launch') || actionVal.contains('webapp')) return 'apps';
    if (_winKeywords.any(desc.contains)) return 'windows';
    if (_navKeywords.any(desc.contains)) return 'navigation';
    return 'custom';
  }
  if (file == 'tiling.lua') {
    if (const ['workspace', 'focus ', 'scratchpad', 'quake', 'group', 'monitor'].any(desc.contains)) {
      if (desc.contains('layout') || desc.contains('gaps') || desc.contains('scaling')) return 'windows';
      return 'navigation';
    }
    return 'windows';
  }
  if (file == 'utilities.lua') {
    if (_mediaKeywords.any(desc.contains)) return 'media';
    if (_clipKeywords.any(desc.contains)) return 'clipboard';
    if (const ['window', 'full screen', 'gaps', 'transparency', 'aspect'].any(desc.contains)) return 'windows';
    if (desc.contains('activity')) return 'apps';
    return 'system';
  }
  if (_clipKeywords.any(desc.contains)) return 'clipboard';
  if (_mediaKeywords.any(desc.contains)) return 'media';
  if (_navKeywords.any(desc.contains)) return 'navigation';
  if (_winKeywords.any(desc.contains)) return 'windows';
  if (_sysKeywords.any(desc.contains)) return 'system';
  if (_appKeywords.any(desc.contains)) return 'apps';
  return 'originals';
}

/// Shortcuts that come with the desktop itself (Omarchy defaults, Maprisma Shell's keybinds,
/// unexplained live Hyprland binds, KDE/COSMIC defaults) count as originals.
bool isOriginalOrigin(String origin) => const ['omarchy', 'shell', 'hyprland', 'kde', 'cosmic'].contains(origin);

// --- Lua & live binding parsing ----------------------------------------------------------------

String _stripLuaComment(String line) {
  String? quote;
  for (var i = 0; i < line.length; i++) {
    final ch = line[i];
    if (quote != null) {
      if (ch == r'\') {
        i++;
      } else if (ch == quote) {
        quote = null;
      }
    } else if (ch == '"' || ch == "'") {
      quote = ch;
    } else if (ch == '-' && i + 1 < line.length && line[i + 1] == '-') {
      return line.substring(0, i);
    }
  }
  return line;
}

List<String> _splitLuaArgs(String rest) {
  final args = <String>[];
  final buf = StringBuffer();
  var depthParen = 1;
  var depthBrace = 0;
  String? quote;
  for (var i = 0; i < rest.length; i++) {
    final ch = rest[i];
    if (quote != null) {
      buf.write(ch);
      if (ch == r'\' && i + 1 < rest.length) {
        buf.write(rest[++i]);
      } else if (ch == quote) {
        quote = null;
      }
    } else if (ch == '"' || ch == "'") {
      quote = ch;
      buf.write(ch);
    } else if (ch == '(') {
      depthParen++;
      buf.write(ch);
    } else if (ch == ')') {
      depthParen--;
      if (depthParen == 0) {
        args.add(buf.toString().trim());
        break;
      }
      buf.write(ch);
    } else if (ch == '{') {
      depthBrace++;
      buf.write(ch);
    } else if (ch == '}') {
      depthBrace = math.max(0, depthBrace - 1);
      buf.write(ch);
    } else if (ch == ',' && depthParen == 1 && depthBrace == 0) {
      args.add(buf.toString().trim());
      buf.clear();
    } else {
      buf.write(ch);
    }
  }
  return args;
}

String? _unquoteLua(String expr) {
  final s = expr.trim();
  if (s.length >= 2 && s[0] == s[s.length - 1] && (s[0] == '"' || s[0] == "'")) {
    var inner = s.substring(1, s.length - 1);
    if (s[0] == '"') {
      inner = inner.replaceAll(r'\"', '"').replaceAll(r'\\', r'\');
    }
    return inner;
  }
  return null;
}

(String, String, String) _extractLuaAction(String funcName, String actionExpr) {
  final expr = actionExpr.trim();
  if (funcName.endsWith('bind_toggle')) {
    final tok = _unquoteLua(expr);
    if (tok != null && tok.isNotEmpty) {
      final cmd = 'omarchy-toggle-$tok';
      return ('command', cmd, cmd);
    }
  }
  final quoted = _unquoteLua(expr);
  if (quoted != null) return ('command', quoted, quoted);
  // A plain command line first, so it can be edited as one.
  if (expr.startsWith('hl.dsp.exec_cmd(') && expr.endsWith(')')) {
    final inner = _unquoteLua(expr.substring('hl.dsp.exec_cmd('.length, expr.length - 1));
    if (inner != null && inner.isNotEmpty) return ('command', inner, inner);
  }
  if (isSafeOmarchyExpr(expr)) return ('omarchy_expr', expr, summarizeShortcutAction('omarchy_expr', expr));
  return ('builtin', expr, '');
}

(List<Map<String, dynamic>>, Set<String>) parseLuaBindings(
  String text,
  String filename, {
  bool expandOmarchyLoops = false,
}) {
  final binds = <Map<String, dynamic>>[];
  final unbinds = <String>{};

  // The comment line just above a bind names it when nothing else does (`-- Close all windows`).
  var lastComment = '';
  for (final rawLine in text.split('\n')) {
    final code = _stripLuaComment(rawLine).trim();
    if (code.isEmpty) {
      final t = rawLine.trim();
      if (t.startsWith('--') && !t.startsWith('---')) {
        lastComment = t.replaceFirst(RegExp(r'^-+\s*'), '').trim();
      } else if (t.isEmpty) {
        lastComment = '';
      }
      continue;
    }
    final un = _unbindRe.firstMatch(code);
    if (un != null) {
      final combo = parseShortcutCombo(un.group(1), allowMouse: true);
      if (combo != null) {
        final cid = shortcutComboId(combo);
        binds.removeWhere((b) => shortcutComboId(b['combo'] as Map<String, dynamic>) == cid);
        unbinds.add(cid);
      }
      continue;
    }
    final cat = _bindConcatRe.firstMatch(code);
    if (cat != null) {
      final func = cat.group(1)!;
      final prefix = cat.group(2)!;
      final keyExpr = cat.group(3)!;
      final desc = cat.group(4) ?? '';
      final rest = cat.group(5) ?? '';
      final km = RegExp(r'"([A-Za-z0-9_]+)"').firstMatch(keyExpr);
      final keyName = km != null ? km.group(1)! : (keyExpr.toLowerCase().contains('slash') ? 'SLASH' : '');
      if (keyName.isNotEmpty) {
        final combo = parseShortcutCombo('$prefix$keyName', allowMouse: true);
        if (combo != null) {
          final args = _splitLuaArgs(rest);
          final (kind, val, summary) = _extractLuaAction(func, args.isNotEmpty ? args.first : '');
          unbinds.remove(shortcutComboId(combo));
          binds.add({
            'combo': combo,
            'description': desc,
            'action_kind': kind,
            'action_value': val,
            'summary': summary,
            'file': filename,
          });
        }
      }
      continue;
    }
    final bm = _bindRe.firstMatch(code);
    if (bm != null) {
      final func = bm.group(1)!;
      final rawKeys = bm.group(2)!;
      if (rawKeys.startsWith('switch:')) continue;
      final combo = parseShortcutCombo(rawKeys, allowMouse: true);
      if (combo == null) continue;
      var desc = bm.group(3) ?? '';
      final rest = bm.group(4) ?? '';
      final args = _splitLuaArgs(rest);
      if (desc.isEmpty) {
        final dm = RegExp(r'description\s*=\s*"([^"]*)"').firstMatch(code);
        if (dm != null) desc = dm.group(1)!;
      }
      // The key-up half of a hold bind (`{ release = true }` on keys bound just before) is the same shortcut.
      if (args.length > 1 && RegExp(r'\brelease\s*=\s*true\b').hasMatch(args[1]) &&
          binds.any((b) => shortcutComboId(b['combo'] as Map<String, dynamic>) == shortcutComboId(combo))) {
        continue;
      }
      final (kind, val, summary) = _extractLuaAction(func, args.isNotEmpty ? args.first : '');
      if (desc.isEmpty && args.isNotEmpty) desc = describeDispatch(args.first);
      if (desc.isEmpty) desc = _xf86Labels['${combo['key']}'.toUpperCase()] ?? '';
      if (desc.isEmpty && kind == 'builtin' && lastComment.length <= 80) desc = lastComment;
      unbinds.remove(shortcutComboId(combo));
      binds.add({
        'combo': combo,
        'description': desc,
        'action_kind': kind,
        'action_value': val,
        'summary': summary,
        'file': filename,
      });
    }
  }

  if (expandOmarchyLoops) {
    if (filename == 'tiling.lua') {
      for (var ws = 1; ws <= 10; ws++) {
        final key = 'code:${ws + 9}';
        binds.add({
          'combo': makeShortcutCombo(const ['SUPER'], key)!,
          'description': 'Switch to workspace $ws',
          'action_kind': 'omarchy_expr',
          'action_value': 'o.workspaces.focus($ws)',
          'summary': 'workspaces.focus($ws)',
          'file': filename,
        });
        binds.add({
          'combo': makeShortcutCombo(const ['SUPER', 'SHIFT'], key)!,
          'description': 'Move window to workspace $ws',
          'action_kind': 'omarchy_expr',
          'action_value': 'o.workspaces.move_window($ws)',
          'summary': 'workspaces.move_window($ws)',
          'file': filename,
        });
        binds.add({
          'combo': makeShortcutCombo(const ['SUPER', 'SHIFT', 'ALT'], key)!,
          'description': 'Move window silently to workspace $ws',
          'action_kind': 'omarchy_expr',
          'action_value': 'o.workspaces.move_window($ws, false)',
          'summary': 'workspaces.move_window($ws, false)',
          'file': filename,
        });
      }
      for (var idx = 1; idx <= 5; idx++) {
        final key = 'code:${idx + 9}';
        binds.add({
          'combo': makeShortcutCombo(const ['SUPER', 'ALT'], key)!,
          'description': 'Switch to group window $idx',
          'action_kind': 'omarchy_expr',
          'action_value': 'hl.dsp.group.active({ index = $idx })',
          'summary': 'group.active($idx)',
          'file': filename,
        });
      }
    } else if (filename == 'utilities.lua') {
      for (var panel = 1; panel <= 9; panel++) {
        final key = 'code:${panel + 9}';
        binds.add({
          'combo': makeShortcutCombo(const ['SUPER', 'CTRL'], key)!,
          'description': 'Bar panel $panel',
          'action_kind': 'omarchy_expr',
          'action_value': '{ panel_at = "right:$panel" }',
          'summary': 'right:$panel',
          'file': filename,
        });
      }
    }
  }
  return (binds, unbinds);
}

// --- Helper-style Lua bindings (Maprisma Shell / Caelestia-like `create_bind(vars.kbX, …)`) ----

/// Labels for the keybind variable names of Maprisma Shell's `variables.lua` (Caelestia
/// heritage). `{n}` is the workspace number inside a `for i = 1, 10` loop.
const _helperVarLabels = <String, String>{
  'kbGoToWs': 'Switch to workspace {n}',
  'kbGoToWsGroup': 'Switch to workspace group {n}',
  'kbMoveWinToWs': 'Move window to workspace {n}',
  'kbMoveWinToWsSilent': 'Move window silently to workspace {n}',
  'kbMoveWinToWsGroup': 'Move window to workspace group {n}',
  'kbMoveWinToWsSpecial': 'Move window to the special workspace',
  'kbMoveWinFromWsSpecial': 'Move window out of the special workspace',
  'kbMoveWinToWsNext': 'Move window to the next workspace',
  'kbMoveWinToWsPrev': 'Move window to the previous workspace',
  'kbNextWs': 'Next workspace',
  'kbPrevWs': 'Previous workspace',
  'kbNextWsGroup': 'Next workspace group',
  'kbPrevWsGroup': 'Previous workspace group',
  'kbWindowCycleNext': 'Cycle to the next window',
  'kbWindowCyclePrev': 'Cycle to the previous window',
  'kbWindowGroupCycleNext': 'Next window in the group',
  'kbWindowGroupCyclePrev': 'Previous window in the group',
  'kbUngroup': 'Move window out of the group',
  'kbToggleGroup': 'Toggle window group',
  'kbGroupLockActive': 'Lock the active group',
  'kbWindowDecreaseWidth': 'Shrink window width',
  'kbWindowIncreaseWidth': 'Expand window width',
  'kbWindowDecreaseHeight': 'Shrink window height',
  'kbWindowIncreaseHeight': 'Expand window height',
  'kbMoveWindow': 'Move window with the mouse',
  'kbResizeWindow': 'Resize window with the mouse',
  'kbCenterWindow': 'Center window',
  'kbNormalizeWindow': 'Normal window size',
  'kbWindowPip': 'Picture-in-picture window',
  'kbPinWindow': 'Pin window',
  'kbWindowFullscreen': 'Full screen',
  'kbWindowBorderedFullscreen': 'Full width',
  'kbToggleWindowFloating': 'Toggle window floating/tiling',
  'kbCloseWindow': 'Close window',
  'kbSpecialWs': 'Toggle scratchpad workspace',
  'kbSystemMonitorWs': 'Toggle system monitor workspace',
  'kbMusicWs': 'Toggle music workspace',
  'kbCommunicationWs': 'Toggle communication workspace',
  'kbTodoWs': 'Toggle to-do workspace',
  'kbTerminal': 'Terminal',
  'kbBrowser': 'Browser',
  'kbEditor': 'Editor',
  'kbFileExplorer': 'File manager',
  'kbAudioSettings': 'Audio settings',
  'kbScreenshot': 'Screenshot',
  'kbScreenshotFreeze': 'Screenshot (frozen screen)',
  'kbScreenshotRegion': 'Screenshot of a region',
  'kbRecord': 'Screenrecording',
  'kbRecordSound': 'Screenrecording with sound',
  'kbRecordRegion': 'Screenrecording of a region',
  'kbColorPicker': 'Color picker',
  'kbMediaToggle': 'Play/pause media',
  'kbMediaNext': 'Next track',
  'kbMediaPrev': 'Previous track',
  'kbMediaStop': 'Stop media',
  'kbVolumeMute': 'Mute audio',
  'kbLauncher': 'Launcher',
  'kbSession': 'Session menu (power)',
  'kbShowSidebar': 'Notification sidebar',
  'kbClearNotifs': 'Clear notifications',
  'kbShowPanels': 'Show bar panels',
  'kbLock': 'Lock system',
  'kbRestoreLock': 'Restore the lock screen',
  'kbSleep': 'Sleep',
  'kbClipboard': 'Clipboard manager',
  'kbClipboardDel': 'Delete from clipboard history',
  'kbClipboardPasteLatest': 'Type the latest clipboard entry',
  'kbEmoji': 'Emojis',
};

/// Names for the media keys when the bind itself gives none.
const _xf86Labels = <String, String>{
  'XF86AUDIORAISEVOLUME': 'Volume up', 'XF86AUDIOLOWERVOLUME': 'Volume down',
  'XF86AUDIOMUTE': 'Mute audio', 'XF86AUDIOMICMUTE': 'Mute microphone',
  'XF86AUDIOPLAY': 'Play/pause media', 'XF86AUDIOPAUSE': 'Play/pause media',
  'XF86AUDIONEXT': 'Next track', 'XF86AUDIOPREV': 'Previous track', 'XF86AUDIOSTOP': 'Stop media',
  'XF86MONBRIGHTNESSUP': 'Brightness up', 'XF86MONBRIGHTNESSDOWN': 'Brightness down',
  'XF86KBDBRIGHTNESSUP': 'Keyboard brightness up', 'XF86KBDBRIGHTNESSDOWN': 'Keyboard brightness down',
  'XF86CALCULATOR': 'Calculator', 'XF86TOUCHPADTOGGLE': 'Toggle touchpad',
};

/// Plain `name = "value"`, `name = 12` and `name = { "a", "b" }` assignments of a Lua
/// variables table (e.g. `~/.config/hypr/variables.lua`). Values are lists of strings.
Map<String, List<String>> parseLuaVars(String text) {
  final out = <String, List<String>>{};
  final strRe = RegExp(r'''^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|-?\d+(?:\.\d+)?)\s*,?\s*$''');
  final listRe = RegExp(r'^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*\{(.*)\}\s*,?\s*$');
  for (final raw in text.split('\n')) {
    final line = _stripLuaComment(raw);
    final sm = strRe.firstMatch(line);
    if (sm != null) {
      final v = sm.group(2)!;
      out[sm.group(1)!] = [_unquoteLua(v) ?? v];
      continue;
    }
    final lm = listRe.firstMatch(line);
    if (lm != null) {
      final body = lm.group(2)!;
      final items = [for (final m in _quotedStringRe.allMatches(body)) _unquoteLua(m.group(0)!)!];
      // `{}` switches a bind off; a table of something else (not key strings) is ignored.
      if (items.isNotEmpty || body.trim().isEmpty) out[lm.group(1)!] = items;
    }
  }
  return out;
}

/// Split [expr] on [sep] at the top level (outside quotes, parens and braces).
List<String> _splitTopLevel(String expr, String sep) {
  final parts = <String>[];
  var depth = 0;
  String? quote;
  var start = 0;
  for (var i = 0; i < expr.length; i++) {
    final ch = expr[i];
    if (quote != null) {
      if (ch == r'\') {
        i++;
      } else if (ch == quote) {
        quote = null;
      }
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
    } else if (ch == '(' || ch == '{' || ch == '[') {
      depth++;
    } else if (ch == ')' || ch == '}' || ch == ']') {
      depth--;
    } else if (depth == 0 && expr.startsWith(sep, i)) {
      parts.add(expr.substring(start, i).trim());
      start = i + sep.length;
      i += sep.length - 1;
    }
  }
  parts.add(expr.substring(start).trim());
  return parts;
}

/// Evaluate a key expression to every key chord it stands for, plus the variable it came from.
List<(String, String?)> _evalKeyExpr(String expr, Map<String, String> env, Map<String, List<String>> vars, [int level = 0]) {
  final e = expr.trim();
  // nested `{…}` / extend_keybind(…) in someone's config: bounded recursion
  if (e.isEmpty || e == 'nil' || level > _maxKeyExprDepth) return const [];
  final q = _unquoteLua(e);
  if (q != null && _splitTopLevel(e, '..').length == 1) return [(q, null)];
  if (e.startsWith('{') && e.endsWith('}')) {
    return [for (final part in _splitTopLevel(e.substring(1, e.length - 1), ',')) ..._evalKeyExpr(part, env, vars, level + 1)];
  }
  final ext = RegExp(r'^extend_keybind\((.*)\)$').firstMatch(e);
  if (ext != null) {
    final args = _splitTopLevel(ext.group(1)!, ',');
    if (args.length != 2) return const [];
    final suffix = _evalScalar(args[1], env, vars);
    if (suffix == null) return const [];
    return [for (final (base, v) in _evalKeyExpr(args[0], env, vars, level + 1)) ('$base + $suffix', v)];
  }
  final vm = RegExp(r'^vars\.([A-Za-z_][A-Za-z0-9_]*)$').firstMatch(e);
  if (vm != null) return [for (final v in vars[vm.group(1)!] ?? const <String>[]) (v, vm.group(1))];
  final concat = _splitTopLevel(e, '..');
  if (concat.length > 1) {
    final buf = StringBuffer();
    for (final part in concat) {
      final v = _evalScalar(part, env, vars);
      if (v == null) return const [];
      buf.write(v);
    }
    return [(buf.toString(), null)];
  }
  final local = env[e];
  return local != null ? [(local, null)] : const [];
}

/// Evaluate a scalar string expression (literal, loop variable, `vars.x`, `a .. b`).
String? _evalScalar(String expr, Map<String, String> env, Map<String, List<String>> vars) {
  final parts = _splitTopLevel(expr.trim(), '..');
  final buf = StringBuffer();
  for (final raw in parts) {
    final part = raw.trim();
    final q = _unquoteLua(part);
    if (q != null) {
      buf.write(q);
      continue;
    }
    if (part.startsWith('[[') && part.endsWith(']]')) {
      buf.write(part.substring(2, part.length - 2));
      continue;
    }
    if (RegExp(r'^-?\d+(?:\.\d+)?$').hasMatch(part)) {
      buf.write(part);
      continue;
    }
    if (env.containsKey(part)) {
      buf.write(env[part]);
      continue;
    }
    final vm = RegExp(r'^vars\.([A-Za-z_][A-Za-z0-9_]*)$').firstMatch(part);
    final vv = vm != null ? vars[vm.group(1)!] : null;
    if (vv != null && vv.length == 1) {
      buf.write(vv.first);
      continue;
    }
    return null;
  }
  return buf.toString();
}

String _humanizeIdent(String name) {
  final words = name
      .replaceFirst(RegExp(r'^kb'), '')
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
      .replaceAll(RegExp(r'[_:.-]+'), ' ')
      .trim()
      .toLowerCase();
  return words.isEmpty ? name : '${words[0].toUpperCase()}${words.substring(1)}';
}

/// What a helper-bound action does: (kind, value, summary, description hint).
(String, String, String, String) _helperAction(String expr, Map<String, String> env, Map<String, List<String>> vars) {
  final e = expr.trim().replaceAll(RegExp(r'\s*\n\s*'), ' ');
  final exec = RegExp(r'^hl\.dsp\.exec_cmd\((.*)\)$').firstMatch(e);
  if (exec != null) {
    final cmd = _evalScalar(exec.group(1)!, env, vars);
    if (cmd != null && cmd.trim().isNotEmpty) return ('command', cmd, cmd, cmd);
    return ('builtin', e, 'exec_cmd', '');
  }
  final global = RegExp(r'''^hl\.dsp\.global\(\s*["']([^"']+)["']\s*\)$''').firstMatch(e);
  if (global != null) {
    final name = global.group(1)!;
    return ('omarchy_expr', e, name, _humanizeIdent(name.contains(':') ? name.split(':').last : name));
  }
  final ws = RegExp(r'''^fn\.wsaction\(\s*["'](\w+)["']\s*,\s*["'](\w*)["']\s*,\s*(\w+)\s*\)$''').firstMatch(e);
  if (ws != null) {
    final n = env[ws.group(3)!] ?? ws.group(3)!;
    final what = ws.group(1)!;
    final group = ws.group(2)!.isNotEmpty ? ' group' : '';
    final label = switch (what) {
      'focus' => 'Switch to workspace$group $n',
      'move' => 'Move window to workspace$group $n',
      'move_silent' => 'Move window silently to workspace$group $n',
      _ => '${_humanizeIdent(what)} workspace$group $n',
    };
    return ('builtin', e, 'wsaction($what, $n)', label);
  }
  final toggle = RegExp(r'''^fn\.toggle\(\s*["'](\w+)["']\s*\)$''').firstMatch(e);
  if (toggle != null) {
    return ('builtin', e, 'toggle(${toggle.group(1)})', 'Toggle ${toggle.group(1)} workspace');
  }
  if (e.startsWith('function')) return ('builtin', '', 'Lua function', '');
  if (isSafeOmarchyExpr(e)) return ('omarchy_expr', e, summarizeShortcutAction('omarchy_expr', e), describeDispatch(e));
  return ('builtin', e, e.startsWith('hl.dsp.') ? e.substring(7) : '', describeDispatch(e));
}

const _dirWords = {'l': 'left', 'r': 'right', 'u': 'up', 'd': 'down', 'left': 'left', 'right': 'right', 'up': 'up', 'down': 'down'};

/// A readable name for a common `hl.dsp.*(…)` action, or '' when there is none.
String describeDispatch(String expr) {
  final e = expr.trim();
  String? arg(String name) => RegExp('\\b$name\\s*=\\s*(?:"([^"]*)"|(-?[\\w.]+))').firstMatch(e)?.let((m) => m.group(1) ?? m.group(2));
  final m = RegExp(r'^hl\.dsp\.([\w.]+)\(').firstMatch(e);
  if (m == null) return '';
  final fn = m.group(1)!;
  final dir = _dirWords[arg('direction') ?? ''];
  final ws = arg('workspace');
  final mon = arg('monitor');
  String wsName(String w) => switch (w) {
        '+1' || 'm+1' || 'e+1' => 'next workspace',
        '-1' || 'm-1' || 'e-1' => 'previous workspace',
        'previous' || 'previous_per_monitor' => 'former workspace',
        '+10' => 'next workspace group',
        '-10' => 'previous workspace group',
        'e+0' => 'current workspace',
        _ => w.startsWith('special') ? 'special workspace' : 'workspace $w',
      };
  String monName(String v) => _dirWords[v] != null ? 'monitor ${_dirWords[v]}' : (v == '+1' ? 'next monitor' : (v == '-1' ? 'previous monitor' : 'monitor $v'));
  switch (fn) {
    case 'focus':
      if (dir != null) return 'Focus on $dir window';
      if (ws != null) return 'Go to ${wsName(ws)}';
      if (mon != null) return 'Focus ${monName(mon)}';
    case 'window.move':
      if (dir != null) return 'Move window $dir';
      if (ws != null) return 'Move window to ${wsName(ws)}';
      if (mon != null) return 'Move window to ${monName(mon)}';
      final into = _dirWords[arg('into_group') ?? ''];
      if (into != null) return 'Move window into group $into';
      if (arg('out_of_group') != null) return 'Move window out of group';
    case 'window.swap':
      if (dir != null) return 'Swap window $dir';
    case 'workspace.move':
      if (mon != null) return 'Move workspace to ${monName(mon)}';
    case 'window.resize':
      final x = int.tryParse(arg('x') ?? ''), y = int.tryParse(arg('y') ?? '');
      if (x != null && y != null) {
        if (x != 0) return '${x < 0 ? 'Shrink' : 'Expand'} window width by ${x.abs()} px';
        if (y != 0) return '${y < 0 ? 'Shrink' : 'Expand'} window height by ${y.abs()} px';
      }
      return 'Resize window';
    case 'group.active':
      final idx = arg('index');
      if (idx != null) return 'Switch to group window $idx';
    case 'group.next':
      return 'Next window in the group';
    case 'group.prev':
      return 'Previous window in the group';
    case 'group.toggle':
      return 'Toggle window group';
    case 'window.close':
      return 'Close window';
    case 'window.pseudo':
      return 'Pseudo window';
    case 'window.pin':
      return 'Pin window';
    case 'window.center':
      return 'Center window';
    case 'window.float':
      return 'Toggle window floating/tiling';
    case 'window.drag':
      return 'Move window with the mouse';
    case 'window.fullscreen':
      return arg('mode') == 'maximized' ? 'Full width' : 'Full screen';
    case 'window.fullscreen_state':
      return 'Fake full screen';
    case 'workspace.toggle_special':
      return 'Toggle ${arg('name') ?? 'scratchpad'} workspace';
    case 'layout':
      return e.contains('togglesplit') ? 'Toggle window split' : 'Change layout';
    case 'send_shortcut':
      return 'Send a key to the window';
    case 'global':
      final g = RegExp(r'global\(\s*"([^"]+)"').firstMatch(e)?.group(1);
      if (g != null) return _humanizeIdent(g.contains(':') ? g.split(':').last : g);
  }
  return '';
}

extension on RegExpMatch {
  T let<T>(T Function(RegExpMatch) f) => f(this);
}

/// Collect whole Lua statements that start with `create_bind(` (they may span several lines),
/// together with the loop variables in effect (`for i = 1, 10 do`, `local key = i % 10`,
/// `for _, dir in ipairs({ "left", ... }) do`).
/// A JSON list, or empty for anything else (one bad entry in shortcuts.json must not drop the file).
List<Object?> _listOf(Object? v) => v is List ? v : const [];

const _maxKeyExprDepth = 16;
const _maxLoopIterations = 40;
const _maxLoopEnvs = 256;
const _maxHelperCalls = 2000;

List<(String, String, Map<String, String>)> _collectHelperCalls(String text) {
  final out = <(String, String, Map<String, String>)>[];
  final lines = [for (final l in text.split('\n')) _stripLuaComment(l)];

  // Loop frames: (expansions, depth at which the loop was opened).
  final frames = <(List<Map<String, String>>, int)>[];
  var depth = 0;
  final forNum = RegExp(r'^\s*for\s+(\w+)\s*=\s*(\d+)\s*,\s*(\d+)\s+do\s*$');
  final forList = RegExp(r'^\s*for\s+\w+\s*,\s*(\w+)\s+in\s+ipairs\(\s*\{(.*)\}\s*\)\s+do\s*$');
  final forPairs = RegExp(r'^\s*for\s+(\w+)\s*,\s*(\w+)\s+in\s+pairs\(\s*(\w+|\{.*\})\s*\)\s+do\s*$');
  final localTable = RegExp(r'^\s*local\s+(\w+)\s*=\s*(\{.*\})\s*$');
  final tables = <String, List<(String, String)>>{};
  List<(String, String)> tableEntries(String body) => [
        for (final m in RegExp(r"""(?:\[\s*("(?:\\.|[^"\\])*")\s*\]|([A-Za-z_]\w*))\s*=\s*("(?:\\.|[^"\\])*"|-?\d+(?:\.\d+)?)""").allMatches(body))
          (m.group(1) != null ? _unquoteLua(m.group(1)!)! : m.group(2)!, _unquoteLua(m.group(3)!) ?? m.group(3)!),
      ];
  final localMod = RegExp(r'^\s*local\s+(\w+)\s*=\s*(\w+)\s*%\s*(\d+)\s*$');
  final localAlias = RegExp(r'^\s*local\s+(\w+)\s*=\s*(\w+)\s*$');

  int blockDelta(String code) {
    final noStr = code.replaceAll(_quotedStringRe, '""').replaceAll(RegExp(r"'(?:\\.|[^'\\])*'"), "''");
    // `elseif` does not match `\bif\b`, and `for/while … do` count once through `do`.
    final opens = RegExp(r'\b(?:do|if|function|repeat)\b').allMatches(noStr).length;
    final ends = RegExp(r'\b(?:end|until)\b').allMatches(noStr).length;
    return opens - ends;
  }

  List<Map<String, String>> currentEnvs() {
    var envs = <Map<String, String>>[{}];
    for (final (exp, _) in frames) {
      // nested loops multiply: stop at a bounded number of combinations
      final next = <Map<String, String>>[];
      outer:
      for (final a in envs) {
        for (final b in exp) {
          if (next.length >= _maxLoopEnvs) break outer;
          next.add({...a, ...b});
        }
      }
      envs = next;
    }
    return envs;
  }

  var i = 0;
  while (i < lines.length) {
    final code = lines[i];
    final lt = localTable.firstMatch(code);
    if (lt != null) tables[lt.group(1)!] = tableEntries(lt.group(2)!);
    final fn = forNum.firstMatch(code);
    final fl = forList.firstMatch(code);
    final fp = forPairs.firstMatch(code);
    if (fn != null || fl != null || fp != null) {
      final exp = <Map<String, String>>[];
      if (fp != null) {
        final src = fp.group(3)!;
        final entries = src.startsWith('{') ? tableEntries(src) : (tables[src] ?? const <(String, String)>[]);
        for (final (k, v) in entries.take(_maxLoopIterations)) {
          exp.add({fp.group(1)!: k, fp.group(2)!: v});
        }
      } else if (fn != null) {
        // tryParse: a huge bound in someone's hyprland.lua must not break the whole Shortcuts page
        // (an unparsable bound skips the loop instead of guessing)
        final from = int.tryParse(fn.group(2)!), to = int.tryParse(fn.group(3)!);
        if (from != null && to != null) {
          // counted by k, stopping at `to` before stepping on: `n` never passes `to`, so a loop that
          // starts near the largest integer cannot wrap around (no `n++` overflow, no `n - from`)
          for (var k = 0; k < _maxLoopIterations; k++) {
            final n = from + k;
            if (n > to) break;
            exp.add({fn.group(1)!: '$n'});
            if (n == to) break;
          }
        }
      } else {
        for (final m in _quotedStringRe.allMatches(fl!.group(2)!).take(_maxLoopIterations)) {
          exp.add({fl.group(1)!: _unquoteLua(m.group(0)!)!});
        }
      }
      depth++;
      frames.add((exp, depth));
      i++;
      continue;
    }
    final lm = localMod.firstMatch(code) ?? localAlias.firstMatch(code);
    if (lm != null && frames.isNotEmpty) {
      final (exp, d) = frames.removeLast();
      final name = lm.group(1)!, src = lm.group(2)!;
      final mod = lm.groupCount >= 3 ? int.tryParse(lm.group(3) ?? '') : null;
      frames.add((
        [
          for (final env in exp)
            if (env.containsKey(src))
              {...env, name: mod != null ? (mod > 0 ? '${(int.tryParse(env[src]!) ?? 0) % mod}' : '0') : env[src]!}
            else
              env,
        ],
        d,
      ));
      i++;
      continue;
    }
    final cm = RegExp(r'\b(create_bind|hl\.bind)\(').firstMatch(code);
    final idx = cm?.start ?? -1;
    final callName = cm != null ? '${cm.group(1)}(' : '';
    if (idx >= 0 && !RegExp(r'\bfunction\s+create_bind\b').hasMatch(code)) {
      // Gather until the call's parentheses balance.
      final buf = StringBuffer(code.substring(idx + callName.length));
      var bal = 1;
      var j = i;
      String scan(String s) {
        String? quote;
        for (var k = 0; k < s.length; k++) {
          final ch = s[k];
          if (quote != null) {
            if (ch == r'\') {
              k++;
            } else if (ch == quote) {
              quote = null;
            }
          } else if (ch == '"' || ch == "'") {
            quote = ch;
          } else if (ch == '(') {
            bal++;
          } else if (ch == ')') {
            bal--;
          }
        }
        return s;
      }

      scan(code.substring(idx + callName.length));
      while (bal > 0 && j + 1 < lines.length && j - i < 40) {
        j++;
        buf.write('\n');
        buf.write(scan(lines[j]));
      }
      // Blocks opened inside the call (inline `function() … end`) also close inside it.
      for (final env in currentEnvs()) {
        if (out.length >= _maxHelperCalls) break;
        out.add((callName, buf.toString(), env));
      }
      i = j + 1;
      continue;
    }
    depth += blockDelta(code);
    while (frames.isNotEmpty && depth < frames.last.$2) {
      frames.removeLast();
    }
    i++;
  }
  return out;
}

/// Put loop values into an action expression (`direction = dir` → `direction = "left"`).
String _substituteEnv(String expr, Map<String, String> env) {
  if (env.isEmpty) return expr;
  final parts = expr.split(_quotedStringRe);
  final quotes = [for (final m in _quotedStringRe.allMatches(expr)) m.group(0)!];
  final buf = StringBuffer();
  for (var i = 0; i < parts.length; i++) {
    buf.write(parts[i].replaceAllMapped(RegExp(r'(?<![\w.])([A-Za-z_]\w*)(?![\w(])(?!\s*=[^=])'), (m) {
      final v = env[m.group(1)!];
      if (v == null) return m.group(0)!;
      return RegExp(r'^-?\d+(?:\.\d+)?$').hasMatch(v) ? v : escapeLuaString(v);
    }));
    if (i < quotes.length) buf.write(quotes[i]);
  }
  return buf.toString();
}

/// Parse helper-style bindings such as Maprisma Shell's
/// `create_bind(vars.kbTerminal, hl.dsp.exec_cmd(vars.terminal))`, resolving `vars.*` from
/// [vars] (its `variables.lua`) and unrolling simple `for` loops.
List<Map<String, dynamic>> parseHelperLuaBindings(String text, String filename, Map<String, List<String>> vars) {
  final out = <Map<String, dynamic>>[];
  final seen = <String>{};
  for (final (name, call, env) in _collectHelperCalls(text)) {
    final args = _splitLuaArgs(call);
    if (args.length < 2) continue;
    // A plain `hl.bind("KEYS", …)` outside a loop is parseLuaBindings' job.
    if (name == 'hl.bind(' && env.isEmpty && _splitTopLevel(args[0], '..').length == 1) continue;
    final keys = _evalKeyExpr(args[0], env, vars);
    final (kind, val, summary, hint) = _helperAction(_substituteEnv(args[1], env), env, vars);
    var explicitDesc = '';
    if (args.length > 2) {
      final dm = RegExp(r'description\s*=\s*"([^"]*)"').firstMatch(args[2]);
      if (dm != null) explicitDesc = dm.group(1)!;
    }
    for (final (rawKeys, varName) in keys) {
      final combo = parseShortcutCombo(rawKeys, allowMouse: true);
      if (combo == null) continue;
      final cid = shortcutComboId(combo);
      if (!seen.add(cid)) continue;
      var desc = explicitDesc;
      final xf86 = _xf86Labels['${combo['key']}'.toUpperCase()];
      if (desc.isNotEmpty) {
        // given by the bind itself
      } else if (xf86 != null && varName == null) {
        desc = xf86;
      } else if (varName != null && _helperVarLabels.containsKey(varName)) {
        desc = _helperVarLabels[varName]!.replaceAll('{n}', env['i'] ?? env.values.firstOrNull ?? '');
      } else if (hint.isNotEmpty) {
        desc = hint;
      } else if (varName != null) {
        desc = _humanizeIdent(varName);
      }
      out.add({
        'combo': combo,
        'description': desc,
        'action_kind': kind,
        'action_value': val,
        'summary': summary,
        'file': filename,
      });
    }
  }
  return out;
}

/// Short text for a live bind that Hyprland reports without a description.
String liveDispatcherLabel(String dispatcher, String arg) {
  final m = RegExp(r'^HL\.Dispatcher\((\w+)\)$').firstMatch(dispatcher);
  if (m != null) return _humanizeIdent(m.group(1)!);
  if (dispatcher.startsWith('function')) return tr('Lua function');
  if (dispatcher == 'exec' && arg.isNotEmpty) return arg;
  return dispatcher.isEmpty ? '' : (arg.isNotEmpty ? '$dispatcher $arg' : dispatcher);
}

List<Map<String, dynamic>> parseLiveHyprBinds(String text) {
  final out = <Map<String, dynamic>>[];
  for (final block in text.split(RegExp(r'\r?\n\s*\r?\n'))) {
    final fields = <String, String>{};
    for (final line in block.split('\n')) {
      final trimmed = line.trim();
      final idx = trimmed.indexOf(':');
      if (idx <= 0) continue;
      final name = trimmed.substring(0, idx).trim();
      final val = trimmed.substring(idx + 1).trim();
      fields.putIfAbsent(name, () => val);
    }
    if (!fields.containsKey('modmask') || (fields['submap'] ?? '').isNotEmpty) continue;
    final mask = int.tryParse(fields['modmask']!);
    if (mask == null) continue;
    var rawKey = (fields['key'] ?? '').trim();
    if (rawKey.contains(' + ')) rawKey = rawKey.split(' + ').last.trim();
    final kcStr = (fields['keycode'] ?? '0').trim();
    if (rawKey.isEmpty && kcStr.isNotEmpty && kcStr != '0') rawKey = 'code:$kcStr';
    if (rawKey.isEmpty || rawKey == 'code:201') continue;
    final combo = makeShortcutCombo(modsFromMask(mask), rawKey, allowMouse: true);
    if (combo == null) continue;
    final desc = (fields['description'] ?? '').trim();
    final dispatcher = (fields['dispatcher'] ?? '').trim();
    final arg = (fields['arg'] ?? '').trim();
    // Hyprland 0.55+ Lua binds often come without a description (e.g. Maprisma Shell's
    // keybinds.lua). They are still real shortcuts: keep them; the Lua sources name them.
    out.add({
      'combo': combo,
      'flags': (fields['flags'] ?? '').trim(),
      'mask': mask,
      'key': '${combo['key']}'.toLowerCase(),
      'keycode': int.tryParse(kcStr) ?? 0,
      'description': desc,
      'dispatcher': dispatcher,
      'arg': arg,
    });
  }
  return out;
}

// --- ShortcutsService --------------------------------------------------------------------------

final class ShortcutsService {
  ShortcutsService(this.ctx, this.startDetached, {NativeShortcutsFactory? nativeFor})
      : _nativeFor = nativeFor ?? defaultNativeShortcuts;

  final Ctx ctx;
  final Future<bool> Function(String exe, [List<String> args]) startDetached;
  final NativeShortcutsFactory _nativeFor;

  /// The KDE / COSMIC backend; null on Hyprland, where the state is rendered to Lua.
  late final NativeShortcuts? native = _nativeFor(ctx);

  /// Where an original shortcut comes from when the page does not say.
  String get _defaultSource => switch (native?.id) { 'kde' => 'KDE', 'cosmic' => 'COSMIC', _ => 'Omarchy' };

  /// Action kinds this desktop can bind.
  List<String> get actionKinds => native != null ? const ['command', 'launch', 'native'] : const ['command', 'launch', 'omarchy_expr'];

  bool _validValue(String kind, String val) => switch (kind) {
        'omarchy_expr' => native == null && isSafeOmarchyExpr(val),
        'native' => native?.validNative(val) ?? false,
        _ => true,
      };

  final List<(Map<String, dynamic>, String)> _undoStack = [];
  bool _capturing = false;
  int _seqCounter = 0;

  String get hyprDir => p.join(ctx.paths.config, 'hypr');
  String get luaFile => p.join(hyprDir, shortcutsLuaName);
  /// One state per desktop: the same home folder is shared by Hyprland, KDE and COSMIC sessions.
  String get stateFile => p.join(ctx.paths.config, appFolder, native == null ? 'shortcuts.json' : 'shortcuts-${native!.id}.json');

  String _nextId(String prefix) {
    _seqCounter++;
    return '$prefix-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-$_seqCounter';
  }

  Map<String, dynamic> _emptyState() => {
    'custom': <Map<String, dynamic>>[],
    'overrides': <Map<String, dynamic>>[],
    'disabled': <Map<String, dynamic>>[],
  };

  Map<String, dynamic> normalizeState(Object? raw) {
    if (raw is! Map) return _emptyState();
    final out = _emptyState();
    final customOut = out['custom'] as List<Map<String, dynamic>>;
    final overridesOut = out['overrides'] as List<Map<String, dynamic>>;
    final disabledOut = out['disabled'] as List<Map<String, dynamic>>;

    for (final item in _listOf(raw['custom'])) {
      if (item is! Map) continue;
      final combo = makeShortcutCombo(_listOf(item['mods']), item['key'], then: item['then']);
      if (combo == null) continue;
      final kind = '${item['action_kind'] ?? 'command'}';
      if (!actionKinds.contains(kind)) continue;
      final val = _cleanCmd(item['action_value']);
      if (val.isEmpty) continue;
      if (!_validValue(kind, val)) continue;
      final id = '${item['id'] ?? ''}';
      final cat = '${item['category'] ?? 'custom'}';
      customOut.add({
        'id': _idRe.hasMatch(id) ? id : _nextId('sc'),
        'mods': combo['mods'],
        'key': combo['key'],
        if (combo.containsKey('then')) 'then': combo['then'],
        'description': _cleanText(item['description']).isEmpty ? summarizeShortcutAction(kind, val) : _cleanText(item['description']),
        'action_kind': kind,
        'action_value': val,
        'category': editableShortcutCategories.contains(cat) ? cat : 'custom',
        'replaces': _cleanText(item['replaces']),
      });
    }

    for (final item in _listOf(raw['overrides'])) {
      if (item is! Map) continue;
      final orig = makeShortcutCombo(_listOf(item['orig_mods']), item['orig_key'], allowMouse: true);
      final combo = makeShortcutCombo(_listOf(item['mods']), item['key'], then: item['then']);
      if (orig == null || combo == null) continue;
      final kind = '${item['action_kind'] ?? 'command'}';
      if (!actionKinds.contains(kind)) continue;
      final val = _cleanCmd(item['action_value']);
      if (val.isEmpty) continue;
      if (!_validValue(kind, val)) continue;
      final id = '${item['id'] ?? ''}';
      final cat = '${item['category'] ?? 'originals'}';
      overridesOut.add({
        'id': _idRe.hasMatch(id) ? id : _nextId('ov'),
        'orig_mods': orig['mods'],
        'orig_key': orig['key'],
        'orig_source': _cleanText(item['orig_source'], limit: 60),
        'mods': combo['mods'],
        'key': combo['key'],
        if (combo.containsKey('then')) 'then': combo['then'],
        'description': _cleanText(item['description']).isEmpty ? summarizeShortcutAction(kind, val) : _cleanText(item['description']),
        'action_kind': kind,
        'action_value': val,
        'category': (editableShortcutCategories.contains(cat) || cat == 'originals') ? cat : 'originals',
        'replaces': _cleanText(item['replaces']),
      });
    }

    for (final item in _listOf(raw['disabled'])) {
      if (item is! Map) continue;
      final combo = makeShortcutCombo(_listOf(item['mods']), item['key'], allowMouse: true);
      if (combo == null) continue;
      final cat = '${item['category'] ?? 'originals'}';
      final ak = '${item['action_kind'] ?? ''}';
      final av = _cleanCmd(item['action_value']);
      disabledOut.add({
        'mods': combo['mods'],
        'key': combo['key'],
        'description': _cleanText(item['description']).isEmpty ? shortcutComboLabel(combo) : _cleanText(item['description']),
        'source': _cleanText(item['source'], limit: 60),
        'category': (editableShortcutCategories.contains(cat) || cat == 'originals') ? cat : 'originals',
        if (actionKinds.contains(ak) && av.isNotEmpty) ...{'action_kind': ak, 'action_value': av},
      });
    }
    return out;
  }

  Map<String, dynamic> loadState() {
    try {
      final f = File(stateFile);
      if (!f.existsSync()) return _emptyState();
      return normalizeState(jsonDecode(f.readAsStringSync()));
    } on Object {
      return _emptyState();
    }
  }

  String? _readTextBounded(File f, {int maxBytes = 512 * 1024}) {
    try {
      if (!f.existsSync() || f.lengthSync() > maxBytes) return null;
      return f.readAsStringSync();
    } on Object {
      return null;
    }
  }

  Future<Map<String, String>> _loadKeycodeMap() async {
    final map = Map<String, String>.of(_fallbackKeycodes);
    if (ctx.runner.which('xkbcli') == null) return map;
    String layout = '';
    String variant = '';
    if (ctx.runner.which('hyprctl') != null) {
      for (final opt in ['input:kb_layout', 'input:kb_variant']) {
        final r = await ctx.runner.run(['hyprctl', 'getoption', opt, '-j'], timeout: const Duration(seconds: 2));
        if (!r.ok) continue;
        try {
          final parsed = jsonDecode(r.stdout);
          final raw = parsed is Map ? parsed['str'] : null;
          if (raw is String && raw != '[[EMPTY]]') {
            final first = raw.split(',').first.trim();
            if (RegExp(r'^[A-Za-z0-9_-]{0,32}$').hasMatch(first)) {
              if (opt.endsWith('layout')) {
                layout = first;
              } else {
                variant = first;
              }
            }
          }
        } on Object {
          // ignore
        }
      }
    }
    final argv = <String>['xkbcli', 'compile-keymap'];
    if (layout.isNotEmpty) {
      argv.addAll(['--layout', layout]);
      if (variant.isNotEmpty) argv.addAll(['--variant', variant]);
    }
    final res = await ctx.runner.run(argv, timeout: const Duration(seconds: 3));
    if (!res.ok || res.stdout.isEmpty) return map;
    var section = '';
    final codeByName = <String, String>{};
    final symByName = <String, String>{};
    var openKey = '';
    final codeRe = RegExp(r'<([A-Za-z0-9_]+)>\s*=\s*([0-9]+)\s*;');
    final symInlineRe = RegExp(r'key\s*<([A-Za-z0-9_]+)>\s*\{\s*\[\s*([^,\s\]]+)');
    final symOpenRe = RegExp(r'key\s*<([A-Za-z0-9_]+)>\s*\{');
    final symBlockRe = RegExp(r'symbols\[[^\]]*\]\s*=\s*\[\s*([^,\s\]]+)');
    for (final line in res.stdout.split('\n')) {
      if (line.contains('xkb_keycodes')) {
        section = 'codes';
        continue;
      }
      if (line.contains('xkb_symbols')) {
        section = 'syms';
        continue;
      }
      if (section == 'codes') {
        final m = codeRe.firstMatch(line);
        if (m != null) codeByName[m.group(1)!] = m.group(2)!;
      } else if (section == 'syms') {
        final m = symInlineRe.firstMatch(line);
        if (m != null) {
          symByName[m.group(1)!] = m.group(2)!;
          openKey = '';
        } else {
          final m2 = symOpenRe.firstMatch(line);
          if (m2 != null) {
            openKey = m2.group(1)!;
          } else if (openKey.isNotEmpty) {
            final m3 = symBlockRe.firstMatch(line);
            if (m3 != null) {
              symByName[openKey] = m3.group(1)!;
              openKey = '';
            }
          }
        }
      }
    }
    for (final entry in codeByName.entries) {
      final sym = symByName[entry.key] ?? '';
      if (sym.isNotEmpty && sym != 'NoSymbol') {
        final up = sym.toUpperCase();
        map[entry.value] = _printedSyms[up] ?? (up.length == 1 ? up : (_prettyKeys[up] ?? sym));
      }
    }
    return map;
  }

  List<Map<String, dynamic>> _readOmarchyDefaults() {
    final omarchyRoot = ctx.environment['OMARCHY_PATH']?.trim().isNotEmpty == true
        ? ctx.environment['OMARCHY_PATH']!
        : p.join(ctx.paths.root, 'usr/share/omarchy');
    final dir = Directory(p.join(omarchyRoot, 'default/hypr/bindings'));
    if (!dir.existsSync()) return const [];
    final files = listDirSafe(dir).whereType<File>().where((f) => f.path.endsWith('.lua')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    var region = 'global';
    final regFile = File(ctx.environment['OMARCHY_REGION_FILE'] ?? p.join(ctx.paths.root, 'etc/omarchy/region'));
    final regText = _readTextBounded(regFile, maxBytes: 256);
    if (regText != null && regText.trim().isNotEmpty) {
      final cand = regText.trim().split('\n').first.trim();
      if (RegExp(r'^[a-z0-9_-]{1,32}$').hasMatch(cand)) region = cand;
    }
    var regPath = File(p.join(dir.path, 'regions', '$region.lua'));
    if (!regPath.existsSync()) regPath = File(p.join(dir.path, 'regions', 'global.lua'));
    if (regPath.existsSync()) files.add(regPath);

    final out = <Map<String, dynamic>>[];
    for (final file in files) {
      final text = _readTextBounded(file);
      if (text == null) continue;
      final (binds, _) = parseLuaBindings(text, p.basename(file.path), expandOmarchyLoops: true);
      for (final b in binds) {
        out.add({...b, 'origin': 'omarchy', 'source_label': 'Omarchy'});
      }
    }
    return out;
  }

  (List<Map<String, dynamic>>, Set<String>) _readUserBinds() {
    final dir = Directory(hyprDir);
    if (!dir.existsSync()) return (const [], const {});
    const orderHint = {'bindings.lua': 0, 'hypr-user.lua': 1, 'simple-launcher-shortcuts.lua': 2, 'theme-manager-shortcuts.lua': 3};
    // Top-level files plus one level of sub-folders (Maprisma Shell keeps its binds in
    // hyprland/keybinds.lua). The folders are those Hyprland's own config loads from.
    final files = <File>[];
    for (final ent in listDirSafe(dir, followLinks: false)) {
      if (ent is File) {
        files.add(ent);
      } else if (ent is Directory && !p.basename(ent.path).startsWith('.')) {
        files.addAll(listDirSafe(ent, followLinks: false).whereType<File>()); // unreadable folder: skipped
      }
    }
    String rel(File f) => p.relative(f.path, from: hyprDir);
    files
      ..retainWhere((f) {
        final name = p.basename(f.path);
        return name.endsWith('.lua') && name != shortcutsLuaName && rel(f) != 'hyprland.lua';
      })
      ..sort((a, b) {
        final na = rel(a), nb = rel(b);
        // Sub-folder files (the shell's defaults) load before the user's own top-level files.
        final da = na.contains('/') ? -1 : (orderHint[na] ?? 1), db = nb.contains('/') ? -1 : (orderHint[nb] ?? 1);
        final c = da.compareTo(db);
        return c != 0 ? c : na.compareTo(nb);
      });

    // Variables for helper-style binds (`vars.kbTerminal`), from variables.lua next to them.
    // hypr-vars.lua holds the user's overrides (merged over variables.lua by hyprland.lua).
    final vars = <String, List<String>>{};
    for (final name in const ['variables.lua', 'hypr-vars.lua']) {
      final varsText = _readTextBounded(File(p.join(hyprDir, name)));
      if (varsText != null) vars.addAll(parseLuaVars(varsText));
    }

    final binds = <Map<String, dynamic>>[];
    final unbinds = <String>{};
    for (final file in files) {
      final text = _readTextBounded(file);
      if (text == null) continue;
      final name = rel(file);
      // Maprisma Shell's own config (Caelestia heritage) lives in hypr/hyprland/*.lua.
      final isShell = p.dirname(name) == 'hyprland';
      final (fb, fu) = parseLuaBindings(text, name);
      final helper = parseHelperLuaBindings(text, name, vars);
      for (final cid in fu) {
        binds.removeWhere((b) => shortcutComboId(b['combo'] as Map<String, dynamic>) == cid);
        unbinds.add(cid);
      }
      for (final b in [...fb, ...helper]) {
        unbinds.remove(shortcutComboId(b['combo'] as Map<String, dynamic>));
        final origin = (name == 'simple-launcher-shortcuts.lua' || name == 'maprisma-launcher-shortcuts.lua')
            ? 'app_manager'
            : (name == 'theme-manager-shortcuts.lua' ? 'theme_manager' : (isShell ? 'shell' : 'user'));
        final srcLabel = name == 'simple-launcher-shortcuts.lua'
            ? 'App Manager'
            : name == 'maprisma-launcher-shortcuts.lua'
            ? 'Maprisma Launcher'
            : (name == 'theme-manager-shortcuts.lua' ? 'Theme Manager' : (isShell ? 'Maprisma Shell' : name));
        binds.add({...b, 'origin': origin, 'source_label': srcLabel});
      }
    }
    return (binds, unbinds);
  }

  List<Map<String, dynamic>> _buildItems({
    required Map<String, dynamic> state,
    required bool liveOk,
    required List<Map<String, dynamic>> liveBinds,
    required List<Map<String, dynamic>> defaults,
    required List<Map<String, dynamic>> userBinds,
    required Set<String> userUnbinds,
    required Map<String, String> keycodeMap,
    Set<String> originalSources = const {'Omarchy', 'Maprisma Shell', 'Hyprland'},
  }) {
    final defByKey = <String, Map<String, dynamic>>{};
    for (final d in defaults) {
      final c = d['combo'] as Map<String, dynamic>;
      defByKey['${shortcutModMask(c)}|${'${c['key']}'.toLowerCase()}'] = d;
    }
    final userByKey = <String, Map<String, dynamic>>{};
    for (final u in userBinds) {
      final c = u['combo'] as Map<String, dynamic>;
      userByKey['${shortcutModMask(c)}|${'${c['key']}'.toLowerCase()}'] = u;
    }

    final items = <Map<String, dynamic>>[];
    final managedChords = <String>{};
    final disabledChords = <String>{};

    for (final sc in (state['custom'] as List).cast<Map<String, dynamic>>()) {
      final combo = makeShortcutCombo((sc['mods'] as List), sc['key'], then: sc['then']);
      if (combo == null) continue;
      managedChords.add(shortcutComboId(combo));
      if (combo.containsKey('then')) managedChords.add(shortcutComboId(shortcutLeader(combo)));
      final item = <String, dynamic>{
        'id': sc['id'],
        'entry_type': 'custom',
        'origin': 'maprisma_settings',
        'source_label': 'Maprisma Settings',
        'combo': combo,
        'description': sc['description'],
        'action_kind': sc['action_kind'],
        'action_value': sc['action_value'],
        'summary': summarizeShortcutAction('${sc['action_kind']}', '${sc['action_value']}'),
        'category': sc['category'],
        'replaces': sc['replaces'] ?? '',
        'file': shortcutsLuaName,
        'can_rebind': true,
        'is_original': false,
        'modified': true,
      };
      item['category'] = categorizeShortcut(item);
      items.add(item);
    }

    for (final ov in (state['overrides'] as List).cast<Map<String, dynamic>>()) {
      final orig = makeShortcutCombo((ov['orig_mods'] as List), ov['orig_key'], allowMouse: true);
      final combo = makeShortcutCombo((ov['mods'] as List), ov['key'], then: ov['then']);
      if (orig == null || combo == null) continue;
      managedChords.add(shortcutComboId(combo));
      if (combo.containsKey('then')) managedChords.add(shortcutComboId(shortcutLeader(combo)));
      disabledChords.add(shortcutComboId(orig));
      final item = <String, dynamic>{
        'id': ov['id'],
        'entry_type': 'override',
        'origin': 'maprisma_settings',
        'source_label': (ov['orig_source'] as String?)?.isNotEmpty == true ? ov['orig_source'] : 'Omarchy',
        'combo': combo,
        'orig_combo': orig,
        'description': ov['description'],
        'action_kind': ov['action_kind'],
        'action_value': ov['action_value'],
        'summary': summarizeShortcutAction('${ov['action_kind']}', '${ov['action_value']}'),
        'category': ov['category'],
        'replaces': ov['replaces'] ?? '',
        'file': shortcutsLuaName,
        'can_rebind': true,
        'is_original': originalSources.contains((ov['orig_source'] as String?)?.isNotEmpty == true ? ov['orig_source'] : 'Omarchy'),
        'modified': true,
      };
      item['category'] = categorizeShortcut(item);
      items.add(item);
    }

    for (final dis in (state['disabled'] as List).cast<Map<String, dynamic>>()) {
      final combo = makeShortcutCombo((dis['mods'] as List), dis['key'], allowMouse: true);
      if (combo == null) continue;
      disabledChords.add(shortcutComboId(combo));
      items.add({
        'id': 'dis:${shortcutModMask(combo)}:${'${combo['key']}'.toLowerCase()}',
        'entry_type': 'disabled',
        'origin': 'disabled',
        'source_label': (dis['source'] as String?)?.isNotEmpty == true ? dis['source'] : 'Omarchy',
        'combo': combo,
        'description': dis['description'],
        'action_kind': (dis['action_kind'] as String?)?.isNotEmpty == true ? dis['action_kind'] : 'builtin',
        'action_value': dis['action_value'] ?? '',
        'summary': '',
        'category': 'disabled',
        'orig_category': dis['category'] ?? 'originals',
        'replaces': '',
        'file': '',
        'can_rebind': false,
        'is_original': originalSources.contains((dis['source'] as String?)?.isNotEmpty == true ? dis['source'] : 'Omarchy'),
        'modified': true,
      });
    }

    final seenLive = <String>{};
    var idx = 0;
    if (liveOk && liveBinds.isNotEmpty) {
      // A key-release bind next to a press bind on the same keys (hold-to-talk) is one shortcut.
      final pressChords = {
        for (final lb in liveBinds)
          if (!'${lb['flags'] ?? ''}'.contains('release')) shortcutComboId(lb['combo'] as Map<String, dynamic>),
      };
      for (final lb in liveBinds) {
        final combo = lb['combo'] as Map<String, dynamic>;
        final cid = shortcutComboId(combo);
        if ('${lb['flags'] ?? ''}'.contains('release') && pressChords.contains(cid)) continue;
        if (managedChords.contains(cid) || disabledChords.contains(cid)) continue;
        final lbDesc = '${lb['description'] ?? ''}';
        if (lbDesc.startsWith('Maprisma Settings, then:')) continue;
        final dedupe = '$cid|${lbDesc.toLowerCase()}';
        if (!seenLive.add(dedupe)) continue;

        final k2 = '${shortcutModMask(combo)}|${'${combo['key']}'.toLowerCase()}';
        final kc = lb['keycode'] as int? ?? 0;
        final kcKey = kc > 0 ? '${shortcutModMask(combo)}|code:$kc' : null;
        Map<String, dynamic>? src = userByKey[k2] ?? (kcKey != null ? userByKey[kcKey] : null);
        src ??= defByKey[k2] ?? (kcKey != null ? defByKey[kcKey] : null);
        if (src == null && lbDesc.isNotEmpty) {
          for (final d in defaults) {
            if (d['description'] == lbDesc && shortcutModMask(d['combo'] as Map<String, dynamic>) == shortcutModMask(combo)) {
              src = d;
              break;
            }
          }
        }
        final origin = src != null ? '${src['origin']}' : (defaults.isNotEmpty ? 'omarchy' : 'hyprland');
        final sourceLabel = src != null ? '${src['source_label']}' : 'Hyprland';
        final actionKind = src != null
            ? '${src['action_kind']}'
            : (lb['dispatcher'] == 'exec' && '${lb['arg']}'.isNotEmpty ? 'command' : 'builtin');
        final actionValue = src != null ? '${src['action_value']}' : (actionKind == 'command' ? '${lb['arg']}' : '');
        final summary = src != null ? '${src['summary']}' : summarizeShortcutAction(actionKind, actionValue);
        final fileName = src != null ? '${src['file']}' : '';
        final srcCombo = src?['combo'] as Map<String, dynamic>?;
        final rawCombo = (srcCombo != null && '${srcCombo['key']}'.startsWith('code:')) ? srcCombo : combo;
        final desc = lbDesc.isNotEmpty
            ? lbDesc
            : (src != null && '${src['description']}'.isNotEmpty
                ? '${src['description']}'
                : (summary.isNotEmpty
                    ? summary
                    : (liveDispatcherLabel('${lb['dispatcher']}', '${lb['arg']}').isNotEmpty
                        ? liveDispatcherLabel('${lb['dispatcher']}', '${lb['arg']}')
                        : shortcutComboLabel(rawCombo, keycodeMap))));
        final canRebind = actionKinds.contains(actionKind) &&
            actionValue.isNotEmpty &&
            !isMouseShortcut(rawCombo);
        final item = <String, dynamic>{
          'id': 'ext:${shortcutModMask(rawCombo)}:${'${rawCombo['key']}'.toLowerCase()}:${idx++}',
          'entry_type': 'external',
          'origin': origin,
          'source_label': sourceLabel,
          'combo': rawCombo,
          'description': desc,
          'action_kind': actionKind,
          'action_value': actionValue,
          'summary': summary,
          'file': fileName,
          'can_rebind': canRebind,
          'is_original': isOriginalOrigin(origin),
          'modified': false,
        };
        item['category'] = categorizeShortcut(item);
        items.add(item);
      }
    } else {
      final combined = <String, Map<String, dynamic>>{};
      for (final d in defaults) {
        final cid = shortcutComboId(d['combo'] as Map<String, dynamic>);
        if (userUnbinds.contains(cid) || managedChords.contains(cid) || disabledChords.contains(cid)) continue;
        combined[cid] = d;
      }
      for (final u in userBinds) {
        final cid = shortcutComboId(u['combo'] as Map<String, dynamic>);
        if (managedChords.contains(cid) || disabledChords.contains(cid)) continue;
        combined[cid] = u;
      }
      for (final src in combined.values) {
        final rawCombo = src['combo'] as Map<String, dynamic>;
        final actionKind = '${src['action_kind']}';
        final actionValue = '${src['action_value']}';
        final canRebind = actionKinds.contains(actionKind) &&
            actionValue.isNotEmpty &&
            !isMouseShortcut(rawCombo);
        final item = <String, dynamic>{
          'id': 'ext:${shortcutModMask(rawCombo)}:${'${rawCombo['key']}'.toLowerCase()}:${idx++}',
          'entry_type': 'external',
          'origin': src['origin'],
          'source_label': src['source_label'],
          'combo': rawCombo,
          'description': '${src['description']}'.isNotEmpty ? src['description'] : shortcutComboLabel(rawCombo, keycodeMap),
          'action_kind': actionKind,
          'action_value': actionValue,
          'summary': src['summary'] ?? '',
          'file': src['file'] ?? '',
          'can_rebind': canRebind,
          'is_original': isOriginalOrigin('${src['origin']}'),
          'modified': false,
        };
        item['category'] = categorizeShortcut(item);
        items.add(item);
      }
    }
    return items;
  }

  /// `shortcuts.get`: live + parsed bindings, keycode labels, undo status.
  Future<Map<String, dynamic>> get() async {
    final nat = native;
    if (nat != null) return _getNative(nat);
    final state = loadState();
    var liveOk = false;
    var liveError = '';
    var liveBinds = <Map<String, dynamic>>[];
    if (ctx.runner.which('hyprctl') != null) {
      final res = await ctx.runner.run(['hyprctl', 'binds'], timeout: const Duration(seconds: 4));
      if (res.ok) {
        liveOk = true;
        liveBinds = parseLiveHyprBinds(res.stdout);
      } else {
        liveError = res.stderr.trim().isNotEmpty ? res.stderr.trim() : tr('hyprctl binds failed');
      }
    } else {
      liveError = tr('hyprctl is missing');
    }
    final defaults = _readOmarchyDefaults();
    final (userBinds, userUnbinds) = _readUserBinds();
    final keycodeMap = await _loadKeycodeMap();
    final items = _buildItems(
      state: state,
      liveOk: liveOk,
      liveBinds: liveBinds,
      defaults: defaults,
      userBinds: userBinds,
      userUnbinds: userUnbinds,
      keycodeMap: keycodeMap,
    );
    return {
      'desktop': ctx.desktop.name,
      'backend': 'hyprland',
      'actionKinds': actionKinds,
      'writable': ctx.desktop == DesktopId.hyprland || ctx.runner.which('hyprctl') != null,
      'liveOk': liveOk,
      'liveError': liveError,
      'canUndo': _undoStack.isNotEmpty,
      'undoLabel': _undoStack.isNotEmpty ? _undoStack.last.$2 : '',
      'keycodeMap': keycodeMap,
      'items': items,
    };
  }

  /// `shortcuts.get` on KDE / COSMIC: the desktop's shortcuts plus the ones from `shortcuts-<desktop>.json`.
  Future<Map<String, dynamic>> _getNative(NativeShortcuts nat) async {
    final state = loadState();
    var readError = '';
    var defaults = <Map<String, dynamic>>[];
    try {
      defaults = await nat.read();
    } on RouteError catch (e) {
      readError = e.message ?? e.code;
    } on Object catch (e) {
      readError = '$e';
    }
    final items = _buildItems(
      state: state,
      liveOk: false,
      liveBinds: const [],
      defaults: defaults,
      userBinds: const [],
      userUnbinds: const {},
      keycodeMap: const {},
      originalSources: {
        for (final d in defaults)
          if (isOriginalOrigin('${d['origin']}')) '${d['source_label']}',
      },
    );
    return {
      'desktop': ctx.desktop.name,
      'backend': nat.id,
      'actionKinds': actionKinds,
      'writable': true,
      // Nothing "live" to miss on these desktops: the page shows readError instead.
      'liveOk': true,
      'liveError': '',
      'readError': readError,
      'canUndo': _undoStack.isNotEmpty,
      'undoLabel': _undoStack.isNotEmpty ? _undoStack.last.$2 : '',
      'keycodeMap': const <String, String>{},
      'items': items,
    };
  }

  // --- Target discovery (Maprisma apps + Omarchy plugins + Desktop apps + Built-in actions) -----

  List<Map<String, dynamic>> listMaprismaTargets() {
    final out = <Map<String, dynamic>>[];
    for (final app in catalog) {
      final open = app.open ?? (app.id == selfApp ? const ['{bin}/maprisma-settings'] : null);
      if (open == null || open.isEmpty) continue;
      final expandedExe = ctx.paths.expand(open.first);
      String? resolvedExe;
      if (isExecutableFile(expandedExe)) {
        resolvedExe = expandedExe;
      } else {
        final onPath = ctx.runner.which(p.basename(expandedExe));
        if (onPath != null && isExecutableFile(onPath)) resolvedExe = onPath;
      }
      if (resolvedExe == null) continue;
      final extraArgs = open.skip(1).map(ctx.paths.expand).toList();
      final cmd = [shellQuote(resolvedExe), for (final a in extraArgs) shellQuote(a)].join(' ');

      final actions = <Map<String, dynamic>>[];
      if (app.id == selfApp) {
        for (final (pageKey, pageLabel) in _settingsManagerPages) {
          actions.add({
            'id': 'page:$pageKey',
            'name': pageLabel,
            'action_kind': 'command',
            'action_value': '${shellQuote(resolvedExe)} --page $pageKey',
          });
        }
      }
      out.add({
        'name': app.name,
        'desktop_id': 'maprisma:${app.id}',
        'desktop_path': '',
        'action_kind': 'command',
        'action_value': cmd,
        'subtitle': 'Maprisma app',
        'category': app.id == selfApp ? 'system' : 'apps',
        'actions': actions,
      });
    }
    out.sort((a, b) {
      final sa = a['desktop_id'] == 'maprisma:$selfApp' ? 0 : 1;
      final sb = b['desktop_id'] == 'maprisma:$selfApp' ? 0 : 1;
      return sa != sb ? sa.compareTo(sb) : '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase());
    });
    return out;
  }

  List<Map<String, dynamic>> listOmarchyPluginTargets() {
    final dir = Directory(p.join(ctx.paths.config, 'omarchy/plugins'));
    if (!dir.existsSync()) return const [];
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    final folders = listDirSafe(dir).whereType<Directory>().take(500).toList()..sort((a, b) => a.path.compareTo(b.path));
    for (final folder in folders) {
      final manifestFile = File(p.join(folder.path, 'manifest.json'));
      final text = _readTextBounded(manifestFile, maxBytes: 64 * 1024);
      if (text == null) continue;
      Map<String, dynamic>? manifest;
      try {
        final parsed = jsonDecode(text);
        if (parsed is Map<String, dynamic>) manifest = parsed;
      } on Object {
        continue;
      }
      if (manifest == null) continue;
      final pid = '${manifest['id'] ?? p.basename(folder.path)}'.trim();
      if (!_pluginIdRe.hasMatch(pid) || !seen.add(pid)) continue;
      final name = _cleanText(manifest['name'] ?? pid, limit: 100);
      final rawKinds = manifest['kinds'];
      final kinds = rawKinds is List ? [for (final e in rawKinds.take(16)) '$e'] : const <String>[];

      // Executable `*-toggle` script (e.g. ai-agents-map-toggle, launcher-toggle, theme-toggle, chords-toggle)
      final toggles = listDirSafe(folder, followLinks: false)
          .whereType<File>()
          .where((f) => p.basename(f.path).endsWith('-toggle') && isExecutableFile(f.path))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      if (toggles.isNotEmpty) {
        final script = toggles.first;
        final tog = shellQuote(script.path);
        final actions = p.basename(script.path) == 'launcher-toggle'
            ? [
                {'id': 'plugins', 'name': 'Widgets & Plugins', 'action_kind': 'command', 'action_value': '$tog plugins'},
              ]
            : <Map<String, dynamic>>[];
        out.add({
          'name': name,
          'desktop_id': pid,
          'desktop_path': '',
          'action_kind': 'command',
          'action_value': tog,
          'subtitle': 'Omarchy plugin · $pid',
          'category': 'apps',
          'actions': actions,
        });
        continue;
      }

      final shortName = pid.split('.').last;
      final shortBin = File(p.join(folder.path, shortName));
      if (FileSystemEntity.typeSync(shortBin.path, followLinks: false) == FileSystemEntityType.file &&
          isExecutableFile(shortBin.path)) {
        out.add({
          'name': name,
          'desktop_id': pid,
          'desktop_path': '',
          'action_kind': 'command',
          'action_value': '${shellQuote(shortBin.path)} --toggle',
          'subtitle': 'Omarchy plugin · $pid',
          'category': pid == 'ubruckhaus.settings-manager' ? 'system' : 'apps',
          'actions': <Map<String, dynamic>>[],
        });
        continue;
      }

      if (kinds.any((k) => const ['bar-widget', 'panel', 'overlay', 'menu'].contains(k))) {
        out.add({
          'name': name,
          'desktop_id': pid,
          'desktop_path': '',
          'action_kind': 'command',
          'action_value': 'omarchy-shell shell toggle $pid',
          'subtitle': 'Omarchy plugin · $pid',
          'category': 'apps',
          'actions': <Map<String, dynamic>>[],
        });
      }
    }
    out.sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
    return out;
  }

  List<Map<String, dynamic>> listDesktopApps([List<Directory>? dirs]) {
    final searchDirs = dirs ??
        [
          Directory(p.join(ctx.paths.data, 'applications')),
          for (final d in (ctx.environment['XDG_DATA_DIRS'] ?? '/usr/local/share:/usr/share').split(':'))
            if (d.trim().isNotEmpty && p.isAbsolute(d.trim())) Directory(p.join(d.trim(), 'applications')),
        ];
    final seen = <String>{};
    final out = <Map<String, dynamic>>[];
    for (final dir in searchDirs) {
      if (!dir.existsSync()) continue;
      final files = <File>[];
      for (final f in listDirSafe(dir)) {
        if (f is File && f.path.endsWith('.desktop')) files.add(f);
        if (files.length >= maxDesktopFilesPerDir) break;
      }
      files.sort((a, b) => a.path.compareTo(b.path));
      for (final file in files) {
        final fname = p.basename(file.path);
        if (seen.contains(fname)) continue;
        final text = _readTextBounded(file, maxBytes: 64 * 1024);
        if (text == null) continue;
        var section = '';
        var name = '';
        var execCmd = '';
        var hidden = false;
        var appType = 'Application';
        final actionOrder = <String>[];
        final actionNames = <String, String>{};
        for (final rawLine in text.split('\n')) {
          final line = rawLine.trim();
          if (line.isEmpty || line.startsWith('#')) continue;
          if (line.startsWith('[') && line.endsWith(']')) {
            section = line.substring(1, line.length - 1).trim();
            continue;
          }
          final eq = line.indexOf('=');
          if (eq <= 0) continue;
          final k = line.substring(0, eq).trim();
          final v = line.substring(eq + 1).trim();
          if (section == 'Desktop Entry') {
            if (k == 'Name' && name.isEmpty) name = _cleanText(v, limit: 100);
            if (k == 'Exec' && execCmd.isEmpty) execCmd = v;
            if ((k == 'NoDisplay' || k == 'Hidden') && v.toLowerCase() == 'true') hidden = true;
            if (k == 'Type') appType = v;
            if (k == 'Actions') actionOrder.addAll(v.split(';').map((s) => s.trim()).where((s) => s.isNotEmpty));
          } else if (section.startsWith('Desktop Action ')) {
            final aid = section.substring('Desktop Action '.length).trim();
            if (aid.isNotEmpty && _idRe.hasMatch(aid) && k == 'Name' && !actionNames.containsKey(aid)) {
              actionNames[aid] = _cleanText(v, limit: 100);
            }
          }
        }
        if (hidden || appType != 'Application' || name.isEmpty || execCmd.isEmpty) continue;
        seen.add(fname);
        final orderedIds = actionOrder.isNotEmpty ? actionOrder : actionNames.keys.toList();
        final actions = <Map<String, dynamic>>[
          for (final aid in orderedIds)
            if ((actionNames[aid] ?? '').isNotEmpty)
              {
                'id': aid,
                'name': actionNames[aid]!,
                'action_kind': 'launch',
                'action_value': '${file.path}:$aid',
              },
        ];
        out.add({
          'name': name,
          'desktop_id': fname,
          'desktop_path': file.path,
          'action_kind': 'launch',
          'action_value': file.path,
          'subtitle': fname,
          'category': 'apps',
          'actions': actions,
        });
      }
    }
    out.sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
    return out;
  }

  /// `shortcuts.targets`: combined installed Maprisma apps, Omarchy plugins, desktop apps & built-in actions.
  Future<Map<String, dynamic>> targets() async {
    final maprisma = listMaprismaTargets();
    final plugins = native == null ? listOmarchyPluginTargets() : const <Map<String, dynamic>>[];
    final desktop = listDesktopApps();
    // Deduplicate desktop entries that already appear via Maprisma catalog (same name + com.maprisma.* id)
    final maprismaNames = {for (final m in maprisma) '${m['name']}'.toLowerCase()};
    final filteredDesktop = [
      for (final d in desktop)
        if (!('${d['desktop_id']}'.startsWith('com.maprisma.') && maprismaNames.contains('${d['name']}'.toLowerCase()))) d,
    ];
    final combined = [...maprisma, ...plugins, ...filteredDesktop];
    final builtins = [
      for (final a in native?.builtinActions() ?? builtinShortcutActions) Map<String, dynamic>.of(a),
      for (final m in maprisma)
        if (m['desktop_id'] == 'maprisma:$selfApp')
          {'id': 'maprisma_settings', 'label': m['name'], 'category': 'system', 'kind': m['action_kind'], 'value': m['action_value']},
    ];
    return {'apps': combined, 'builtins': builtins};
  }

  // --- Lua rendering, persistence & rollback -----------------------------------------------------

  String _dispatcherLua(String kind, String value) {
    if (kind == 'omarchy_expr') {
      final expr = value.trim();
      // a table Omarchy would lower to a command must lower here too, or it is never bound
      if (isSafeOmarchyExpr(expr) && (!expr.startsWith('{') || _omarchyExprToCommand(expr) != null)) return expr;
      return escapeLuaString('true'); // unsupported expression: bound to a no-op, never run as a command
    }
    // Omarchy's o.launch runs "uwsm-app -- " .. target through a shell: quote it (file names are data).
    if (kind == 'launch') return '{ launch = ${escapeLuaString(shellQuote(value))} }';
    return escapeLuaString(value);
  }

  String? _omarchyExprToCommand(String expr) {
    final text = expr.trim();
    if (text == 'o.launch_terminal()') return 'omarchy-launch-terminal';
    final t = omarchyTableAction(text);
    if (t == null || !_omarchyTableValueOk(t.$1, t.$2)) return null;
    final k = t.$1, v = t.$2, focus = t.$3;
    return switch (k) {
      'omarchy' => 'omarchy-launch-$v',
      'menu' => 'omarchy-menu toggle ${shellQuote(v)}',
      'panel' => 'omarchy-shell shell toggle ${shellQuote(v)}',
      'ipc' when v.contains('.') => () {
          final i = v.lastIndexOf('.');
          return 'omarchy-shell ${shellQuote(v.substring(0, i))} ${shellQuote(v.substring(i + 1))}';
        }(),
      'audio' => 'omarchy-audio-output-volume ${shellQuote(v)}',
      'brightness' => 'omarchy-brightness-display ${v == 'raise' ? '+5%' : '5%-'}',
      'panel_at' when v.contains(':') => () {
          final i = v.indexOf(':');
          return 'omarchy-shell -q shell togglePanelAt ${shellQuote(v.substring(0, i))} ${shellQuote(v.substring(i + 1))}';
        }(),
      'tui' => 'omarchy-launch-tui ${shellQuote(v)}',
      'webapp' => 'omarchy-launch-webapp ${shellQuote(v)}',
      // Omarchy: focus + launch → omarchy-launch-or-focus <match> <"uwsm-app -- " .. launch>
      'launch' when focus != null && focus != 'false' && focus != 'true' =>
        'omarchy-launch-or-focus ${shellQuote(focus)} ${shellQuote('uwsm-app -- $v')}',
      // the user's own command line, exactly as Omarchy runs it (o.launch)
      'launch' => 'uwsm-app -- $v',
      _ => null,
    };
  }

  String _twoStepExecLua(String kind, String value) {
    if (kind == 'omarchy_expr' && isSafeOmarchyExpr(value)) {
      final expr = value.trim();
      if (expr.startsWith('hl.dsp.')) return '    hl.dispatch($expr)';
      if (expr.startsWith('o.workspaces.') || expr == 'o.launch_terminal()' || expr == 'o.universal_paste') {
        return "    local _fn = $expr\n    if type(_fn) == 'function' then _fn() else hl.dispatch(_fn) end";
      }
      final cmd = _omarchyExprToCommand(expr);
      if (cmd != null) return '    hl.exec_cmd(${escapeLuaString(cmd)})';
    }
    if (kind == 'omarchy_expr') {
      // never hand an expression we cannot lower to the shell as if it were a command
      final note = 'unsupported action skipped: $value';
      return '    ${luaComment(note.length <= 200 ? note : note.substring(0, 200))}';
    }
    if (kind == 'launch') {
      return '    hl.exec_cmd(${escapeLuaString('uwsm-app -- ${shellQuote(value)}')})';
    }
    return '    hl.exec_cmd(${escapeLuaString(value)})';
  }

  String renderLua(Map<String, dynamic> state) {
    final clean = normalizeState(state);
    final lines = <String>[
      '-- Managed by Maprisma Settings (Shortcuts).',
      '-- Changes here are overwritten on the next save; edit in Maprisma Settings.',
      '',
    ];

    final disabled = List<Map<String, dynamic>>.from(clean['disabled'] as List)
      ..sort((a, b) => shortcutComboString(a).toLowerCase().compareTo(shortcutComboString(b).toLowerCase()));
    if (disabled.isNotEmpty) {
      for (final d in disabled) {
        lines.add(luaComment('${d['description']}: disabled'));
        lines.add('hl.unbind(${escapeLuaString(shortcutComboString(d))})');
      }
      lines.add('');
    }

    final sequences = <String, (Map<String, dynamic>, List<Map<String, dynamic>>)>{};

    final overrides = List<Map<String, dynamic>>.from(clean['overrides'] as List)
      ..sort((a, b) => '${a['description']}'.toLowerCase().compareTo('${b['description']}'.toLowerCase()));
    if (overrides.isNotEmpty) {
      for (final ov in overrides) {
        final origStr = shortcutComboString({'mods': ov['orig_mods'], 'key': ov['orig_key']});
        lines.add(luaComment('${ov['description']} (rebound from $origStr)'));
        lines.add('hl.unbind(${escapeLuaString(origStr)})');
        if ((ov['then'] as String?)?.isNotEmpty == true) {
          final first = shortcutLeader(ov);
          sequences.putIfAbsent(shortcutComboId(first), () => (first, [])).$2.add(ov);
          continue;
        }
        final newStr = shortcutComboString(ov);
        lines.add('hl.unbind(${escapeLuaString(newStr)})');
        lines.add(
          'o.bind(${escapeLuaString(newStr)}, ${escapeLuaString('${ov['description']}')}, '
          '${_dispatcherLua('${ov['action_kind']}', '${ov['action_value']}')})',
        );
      }
      lines.add('');
    }

    final custom = List<Map<String, dynamic>>.from(clean['custom'] as List)
      ..sort((a, b) => '${a['description']}'.toLowerCase().compareTo('${b['description']}'.toLowerCase()));
    if (custom.isNotEmpty) {
      for (final sc in custom) {
        if ((sc['then'] as String?)?.isNotEmpty == true) {
          final first = shortcutLeader(sc);
          sequences.putIfAbsent(shortcutComboId(first), () => (first, [])).$2.add(sc);
          continue;
        }
        final keyStr = shortcutComboString(sc);
        final replaces = '${sc['replaces'] ?? ''}';
        lines.add(luaComment(replaces.isNotEmpty ? '${sc['description']} (replaces: $replaces)' : '${sc['description']}'));
        lines.add('hl.unbind(${escapeLuaString(keyStr)})');
        lines.add(
          'o.bind(${escapeLuaString(keyStr)}, ${escapeLuaString('${sc['description']}')}, '
          '${_dispatcherLua('${sc['action_kind']}', '${sc['action_value']}')})',
        );
      }
      lines.add('');
    }

    final seqGroups = sequences.values.toList()
      ..sort((a, b) => shortcutComboString(a.$1).toLowerCase().compareTo(shortcutComboString(b.$1).toLowerCase()));
    for (final (first, items) in seqGroups) {
      final firstStr = shortcutComboString(first);
      final slug = firstStr.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-|-$'), '');
      final submapName = 'ms-seq-$slug';
      lines.add(luaComment('Two-step shortcuts after ${shortcutComboLabel(first)}'));
      lines.add('hl.unbind(${escapeLuaString(firstStr)})');
      lines.add('hl.define_submap(${escapeLuaString(submapName)}, function()');
      items.sort((a, b) => '${a['then']}'.toLowerCase().compareTo('${b['then']}'.toLowerCase()));
      for (final it in items) {
        lines.add('  ${luaComment('${shortcutKeyLabel('${it['then']}')}: ${it['description']}')}');
        lines.add('  hl.bind(${escapeLuaString('${it['then']}')}, function()');
        lines.add('    hl.dispatch(hl.dsp.submap("reset"))');
        lines.add(_twoStepExecLua('${it['action_kind']}', '${it['action_value']}'));
        lines.add('  end, { description = ${escapeLuaString('${it['description']}')} })');
      }
      lines.add('  hl.bind("catchall", hl.dsp.submap("reset"))');
      lines.add('end)');
      final summary = items.map((it) => '${shortcutKeyLabel('${it['then']}')} ${it['description']}').join(', ');
      final fullDesc = 'Maprisma Settings, then: $summary';
      lines.add(
        'hl.bind(${escapeLuaString(firstStr)}, hl.dsp.submap(${escapeLuaString(submapName)}), '
        '{ description = ${escapeLuaString(fullDesc.length <= 160 ? fullDesc : fullDesc.substring(0, 160))} })',
      );
      lines.add('');
    }

    lines.add(luaComment("Key capture while Maprisma Settings' shortcut dialog is open"));
    lines.add(captureLua);
    lines.add('');
    return lines.join('\n');
  }

  File? _hookTarget() {
    // hypr-user.lua (Maprisma Hyprland setup) when hyprland.lua loads it, else hyprland.lua
    // (Omarchy), as the Displays/Input/Appearance hook (hyprHookFile). A dangling hypr-user.lua link
    // is still that file — and refused —, not a reason to fall back to hyprland.lua.
    final f = hyprHookFile(hyprDir);
    return f == null ? null : File(f);
  }

  void _refuseSymlink(String path) => refuseSymlink(path);

  /// Adds our hook line; the file it was added to now (a rollback removes it from exactly that
  /// file again), or null when nothing was added.
  String? _ensureHook() {
    final target = _hookTarget();
    if (target == null) return null;
    _refuseSymlink(target.path);
    // A regular file of sane size only: a FIFO here must not block every change under the lock.
    final content = readTextCapped(target, maxBytes: 1024 * 1024, followLinks: false);
    if (content == null) throw RouteError('refused', trf('Not a regular file or too large: {0}', [target.path]));
    if (content.split('\n').any(hasShortcutsHookMarker)) return null;
    final sep = content.isEmpty || content.endsWith('\n') ? '' : '\n';
    atomicWrite(target.path, '$content$sep\n$hookLine\n');
    return target.path;
  }

  /// Removes our hook line again (other lines kept; symlinks refused). Best effort for rollbacks.
  void _removeHook(String path) {
    try {
      final target = File(path);
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) return;
      final lines = target.readAsStringSync().split('\n');
      final kept = [for (final l in lines) if (!hasShortcutsHookMarker(l)) l];
      if (kept.length == lines.length) return;
      while (kept.isNotEmpty && kept.last.isEmpty) {
        kept.removeLast();
      }
      atomicWrite(target.path, kept.isEmpty ? '' : '${kept.join('\n')}\n');
    } on Object {
      // the save error is the one to report
    }
  }

  /// Puts back what a save found: the old files, no file where there was none, and no new hook.
  void _rollback(String? oldLua, String? oldState, {required String? hookPath}) {
    if (hookPath != null) _removeHook(hookPath);
    try {
      if (oldLua == null) {
        if (FileSystemEntity.typeSync(luaFile, followLinks: false) == FileSystemEntityType.file) File(luaFile).deleteSync();
      } else {
        atomicWrite(luaFile, oldLua);
      }
    } on Object {
      // keep going: the state file is restored independently
    }
    try {
      if (oldState == null) {
        if (FileSystemEntity.typeSync(stateFile, followLinks: false) == FileSystemEntityType.file) File(stateFile).deleteSync();
      } else {
        atomicWrite(stateFile, oldState);
      }
    } on Object {
      // best effort
    }
  }

  Future<void> _saveAndApply(Map<String, dynamic> nextState, {String? undoLabel}) async {
    final before = loadState();
    final clean = normalizeState(nextState);
    final nat = native;
    // our own files are written in place of what is there: never through a symlink
    _refuseSymlink(stateFile);
    if (nat != null) {
      final oldState = File(stateFile).existsSync() ? File(stateFile).readAsStringSync() : null;
      Directory(p.dirname(stateFile)).createSync(recursive: true);
      atomicWrite(stateFile, '${const JsonEncoder.withIndent('  ').convert(clean)}\n');
      try {
        await nat.apply(clean);
      } on Object catch (e) {
        try {
          if (oldState == null) {
            if (File(stateFile).existsSync()) File(stateFile).deleteSync();
          } else {
            atomicWrite(stateFile, oldState);
          }
        } on Object {
          // keep going: the desktop's own shortcuts are put back below
        }
        try {
          await nat.apply(before);
        } on Object {
          // the first error is the one to report
        }
        if (e is RouteError) rethrow;
        throw RouteError('failed', '$e');
      }
      if (undoLabel != null && undoLabel.isNotEmpty) {
        _undoStack.add((before, undoLabel));
        if (_undoStack.length > 20) _undoStack.removeAt(0);
      }
      return;
    }
    _refuseSymlink(luaFile);
    final oldLua = File(luaFile).existsSync() ? File(luaFile).readAsStringSync() : null;
    final oldState = File(stateFile).existsSync() ? File(stateFile).readAsStringSync() : null;

    var errorsBefore = '';
    final hasHypr = ctx.runner.which('hyprctl') != null;
    if (hasHypr) {
      final pre = await ctx.runner.run(['hyprctl', 'configerrors'], timeout: const Duration(seconds: 5));
      // Without the errors from before, Hyprland's own old errors would look like ours.
      if (!pre.ok) throw RouteError('failed', pre.stderr.trim().isNotEmpty ? pre.stderr.trim() : tr('hyprctl configerrors failed'));
      errorsBefore = pre.stdout.trim();
    }

    String? hookPath;
    try {
      Directory(hyprDir).createSync(recursive: true);
      atomicWrite(luaFile, renderLua(clean));
      hookPath = _ensureHook();
      Directory(p.dirname(stateFile)).createSync(recursive: true);
      atomicWrite(stateFile, '${const JsonEncoder.withIndent('  ').convert(clean)}\n');
    } on Object catch (e) {
      _rollback(oldLua, oldState, hookPath: hookPath);
      if (e is RouteError) rethrow;
      throw RouteError('failed', '$e');
    }

    if (hasHypr) {
      final reload = await ctx.runner.run(['hyprctl', 'reload'], timeout: const Duration(seconds: 10));
      final errs = reload.ok ? await ctx.runner.run(['hyprctl', 'configerrors'], timeout: const Duration(seconds: 5)) : null;
      final errText = errs != null && errs.ok ? errs.stdout.trim() : '';
      final bad = !reload.ok ||
          errs == null ||
          !errs.ok ||
          (errText.isNotEmpty && errText.toLowerCase() != 'no errors' && errText.toLowerCase() != 'none' && errText != errorsBefore);
      if (bad) {
        _rollback(oldLua, oldState, hookPath: hookPath);
        await ctx.runner.run(['hyprctl', 'reload'], timeout: const Duration(seconds: 5));
        throw RouteError('failed', errText.isNotEmpty ? errText : tr('Hyprland rejected the updated shortcuts'));
      }
    }

    if (undoLabel != null && undoLabel.isNotEmpty) {
      _undoStack.add((before, undoLabel));
      if (_undoStack.length > 20) _undoStack.removeAt(0);
    }
  }

  // --- Route handlers (add, update, rebind, remove, reset, disable, restore, undo, test, capture)

  Map<String, dynamic> _requireCombo(Map<String, dynamic> params, {String modsKey = 'mods', String keyName = 'key', bool allowThen = true, bool allowMouse = false}) {
    // Two-step chords ("Super+A, then B") are Hyprland submaps; KDE and COSMIC bind one chord.
    if (native != null && params['then'] != null && '${params['then']}'.trim().isNotEmpty) {
      throw RouteError('bad_params', tr('Two-step shortcuts work on Hyprland only'));
    }
    final mods = params[modsKey];
    if (mods is! List) throw RouteError('bad_params', modsKey);
    final combo = makeShortcutCombo(mods, params[keyName], then: allowThen ? params['then'] : null, allowMouse: allowMouse);
    if (combo == null) throw RouteError('bad_params', keyName);
    return combo;
  }

  Future<Map<String, dynamic>> add(Map<String, dynamic> params) => withStateLock(ctx.paths, () async {
    final combo = _requireCombo(params);
    if ((combo['mods'] as List).isEmpty) throw RouteError('bad_params', tr('Choose at least one modifier key'));
    final kind = '${params['action_kind'] ?? 'command'}';
    if (!actionKinds.contains(kind)) throw RouteError('bad_params', 'action_kind');
    final val = _cleanCmd(params['action_value']);
    if (val.isEmpty) throw RouteError('bad_params', 'action_value');
    if (!_validValue(kind, val)) throw RouteError('bad_params', 'action_value');
    final desc = _cleanText(params['description']).isEmpty ? summarizeShortcutAction(kind, val) : _cleanText(params['description']);
    final cat = '${params['category'] ?? 'custom'}';
    final state = loadState();
    (state['custom'] as List).removeWhere((c) => shortcutsCollide(c as Map<String, dynamic>, combo));
    (state['overrides'] as List).removeWhere((o) => shortcutsCollide(o as Map<String, dynamic>, combo));
    (state['disabled'] as List).removeWhere((d) => shortcutComboId(d as Map<String, dynamic>) == shortcutComboId(combo));
    (state['custom'] as List).add({
      'id': _nextId('sc'),
      'mods': combo['mods'],
      'key': combo['key'],
      if (combo.containsKey('then')) 'then': combo['then'],
      'description': desc,
      'action_kind': kind,
      'action_value': val,
      'category': editableShortcutCategories.contains(cat) ? cat : 'custom',
      'replaces': _cleanText(params['replaces']),
    });
    await _saveAndApply(state, undoLabel: tr('Add shortcut'));
    return get();
      });

  Future<Map<String, dynamic>> update(Map<String, dynamic> params) => withStateLock(ctx.paths, () async {
    final id = '${params['id'] ?? ''}';
    if (!_idRe.hasMatch(id)) throw RouteError('bad_params', 'id');
    final combo = _requireCombo(params);
    if ((combo['mods'] as List).isEmpty) throw RouteError('bad_params', tr('Choose at least one modifier key'));
    final kind = '${params['action_kind'] ?? 'command'}';
    if (!actionKinds.contains(kind)) throw RouteError('bad_params', 'action_kind');
    final val = _cleanCmd(params['action_value']);
    if (val.isEmpty) throw RouteError('bad_params', 'action_value');
    if (!_validValue(kind, val)) throw RouteError('bad_params', 'action_value');
    final desc = _cleanText(params['description']).isEmpty ? summarizeShortcutAction(kind, val) : _cleanText(params['description']);
    final cat = '${params['category'] ?? 'custom'}';

    final state = loadState();
    final custom = (state['custom'] as List).cast<Map<String, dynamic>>();
    if (!custom.any((c) => c['id'] == id)) throw RouteError('not_found', 'id');
    custom.removeWhere((c) => c['id'] == id || shortcutsCollide(c, combo));
    (state['overrides'] as List).removeWhere((o) => shortcutsCollide(o as Map<String, dynamic>, combo));
    (state['disabled'] as List).removeWhere((d) => shortcutComboId(d as Map<String, dynamic>) == shortcutComboId(combo));
    custom.add({
      'id': id,
      'mods': combo['mods'],
      'key': combo['key'],
      if (combo.containsKey('then')) 'then': combo['then'],
      'description': desc,
      'action_kind': kind,
      'action_value': val,
      'category': editableShortcutCategories.contains(cat) ? cat : 'custom',
      'replaces': _cleanText(params['replaces']),
    });
    await _saveAndApply(state, undoLabel: tr('Update shortcut'));
    return get();
      });

  Future<Map<String, dynamic>> rebind(Map<String, dynamic> params) => withStateLock(ctx.paths, () async {
    final orig = _requireCombo(params, modsKey: 'orig_mods', keyName: 'orig_key', allowThen: false, allowMouse: true);
    final combo = _requireCombo(params);
    if ((combo['mods'] as List).isEmpty) throw RouteError('bad_params', tr('Choose at least one modifier key'));
    final kind = '${params['action_kind'] ?? ''}';
    if (!actionKinds.contains(kind)) throw RouteError('bad_params', 'action_kind');
    final val = _cleanCmd(params['action_value']);
    if (val.isEmpty) throw RouteError('bad_params', 'action_value');
    if (!_validValue(kind, val)) throw RouteError('bad_params', 'action_value');
    final desc = _cleanText(params['description']).isEmpty ? summarizeShortcutAction(kind, val) : _cleanText(params['description']);
    final cat = '${params['category'] ?? 'originals'}';
    final ovId = params['override_id'] is String && _idRe.hasMatch(params['override_id'] as String)
        ? params['override_id'] as String
        : null;

    final state = loadState();
    final overrides = (state['overrides'] as List).cast<Map<String, dynamic>>();
    final origId = shortcutComboId(orig);
    final newId = shortcutComboId(combo);
    if (origId == newId) {
      overrides.removeWhere((o) => o['id'] == ovId || shortcutComboId({'mods': o['orig_mods'], 'key': o['orig_key']}) == origId);
      (state['disabled'] as List).removeWhere((d) => shortcutComboId(d as Map<String, dynamic>) == origId);
      await _saveAndApply(state, undoLabel: tr('Reset shortcut'));
      return get();
    }
    (state['custom'] as List).removeWhere((c) => shortcutsCollide(c as Map<String, dynamic>, combo));
    overrides.removeWhere(
      (o) =>
          o['id'] == ovId ||
          shortcutComboId({'mods': o['orig_mods'], 'key': o['orig_key']}) == origId ||
          shortcutsCollide(o, combo),
    );
    (state['disabled'] as List).removeWhere((d) {
      final cid = shortcutComboId(d as Map<String, dynamic>);
      return cid == origId || cid == newId;
    });
    overrides.add({
      'id': ovId ?? _nextId('ov'),
      'orig_mods': orig['mods'],
      'orig_key': orig['key'],
      'orig_source': _cleanText(params['orig_source'], limit: 60).isEmpty ? _defaultSource : _cleanText(params['orig_source'], limit: 60),
      'mods': combo['mods'],
      'key': combo['key'],
      if (combo.containsKey('then')) 'then': combo['then'],
      'description': desc,
      'action_kind': kind,
      'action_value': val,
      'category': (editableShortcutCategories.contains(cat) || cat == 'originals') ? cat : 'originals',
      'replaces': _cleanText(params['replaces']),
    });
    await _saveAndApply(state, undoLabel: tr('Change shortcut'));
    return get();
      });

  Future<Map<String, dynamic>> remove(Map<String, dynamic> params) => withStateLock(ctx.paths, () async {
    final id = '${params['id'] ?? ''}';
    if (!_idRe.hasMatch(id)) throw RouteError('bad_params', 'id');
    final state = loadState();
    (state['custom'] as List).removeWhere((c) => (c as Map)['id'] == id);
    await _saveAndApply(state, undoLabel: tr('Remove shortcut'));
    return get();
      });

  Future<Map<String, dynamic>> reset(Map<String, dynamic> params) => withStateLock(ctx.paths, () async {
    final id = '${params['id'] ?? ''}';
    if (!_idRe.hasMatch(id)) throw RouteError('bad_params', 'id');
    final state = loadState();
    (state['overrides'] as List).removeWhere((o) => (o as Map)['id'] == id);
    await _saveAndApply(state, undoLabel: tr('Reset shortcut'));
    return get();
      });

  Future<Map<String, dynamic>> disable(Map<String, dynamic> params) => withStateLock(ctx.paths, () async {
    final combo = _requireCombo(params, allowThen: false, allowMouse: true);
    final cid = shortcutComboId(combo);
    final state = loadState();
    (state['overrides'] as List).removeWhere((o) {
      final m = o as Map<String, dynamic>;
      return shortcutComboId({'mods': m['orig_mods'], 'key': m['orig_key']}) == cid || shortcutComboId(m) == cid;
    });
    final disabled = (state['disabled'] as List).cast<Map<String, dynamic>>();
    if (!disabled.any((d) => shortcutComboId(d) == cid)) {
      final cat = '${params['category'] ?? 'originals'}';
      final ak = '${params['action_kind'] ?? ''}';
      final av = '${params['action_value'] ?? ''}';
      disabled.add({
        'mods': combo['mods'],
        'key': combo['key'],
        'description': _cleanText(params['description']).isEmpty ? shortcutComboLabel(combo) : _cleanText(params['description']),
        'source': _cleanText(params['source'], limit: 60).isEmpty ? _defaultSource : _cleanText(params['source'], limit: 60),
        'category': (editableShortcutCategories.contains(cat) || cat == 'originals') ? cat : 'originals',
        if (ak.isNotEmpty) 'action_kind': ak,
        if (av.isNotEmpty) 'action_value': av,
      });
    }
    await _saveAndApply(state, undoLabel: tr('Disable shortcut'));
    return get();
      });

  Future<Map<String, dynamic>> restore(Map<String, dynamic> params) => withStateLock(ctx.paths, () async {
    final combo = _requireCombo(params, allowThen: false, allowMouse: true);
    final cid = shortcutComboId(combo);
    final state = loadState();
    (state['disabled'] as List).removeWhere((d) => shortcutComboId(d as Map<String, dynamic>) == cid);
    await _saveAndApply(state, undoLabel: tr('Restore shortcut'));
    return get();
      });

  Future<Map<String, dynamic>> undo() => withStateLock(ctx.paths, () async {
    if (_undoStack.isEmpty) throw RouteError('unavailable', tr('Nothing to undo'));
    final (prevState, label) = _undoStack.last;
    await _saveAndApply(prevState);
    _undoStack.removeLast(); // only once the undo is saved (a failed one can be tried again)
    return {...await get(), 'undone': label};
      });

  Future<Map<String, dynamic>> _dispatchLua(String expr) async {
    final res = await ctx.runner.run(['hyprctl', 'dispatch', expr], timeout: const Duration(seconds: 4));
    final out = res.stdout.trim();
    if (!res.ok || out.toLowerCase().startsWith('error')) {
      throw RouteError('failed', out.isNotEmpty ? out : (res.stderr.trim().isNotEmpty ? res.stderr.trim() : tr('hyprctl dispatch failed')));
    }
    return {'ok': true};
  }

  /// `shortcuts.test`: runs a shortcut's action right now via Hyprland Lua dispatch.
  Future<Map<String, dynamic>> testAction(Map<String, dynamic> params) async {
    final kind = '${params['action_kind'] ?? ''}';
    final val = _cleanCmd(params['action_value']);
    if (val.isEmpty) throw RouteError('bad_params', 'action_value');
    final nat = native;
    if (nat != null) {
      if (!actionKinds.contains(kind) || !_validValue(kind, val)) throw RouteError('bad_params', 'action_kind');
      await nat.test(kind, val);
      return {'ok': true};
    }
    final hasHypr = ctx.runner.which('hyprctl') != null;
    if (kind == 'command') {
      if (hasHypr) return _dispatchLua('hl.dsp.exec_cmd(${escapeLuaString(val)})');
      final sh = ctx.runner.which('sh') ?? '/bin/sh';
      if (!await startDetached(sh, ['-c', val])) throw RouteError('failed', tr('Could not start command'));
      return {'ok': true};
    }
    if (kind == 'launch') {
      final cmd = 'uwsm-app -- ${shellQuote(val)}';
      if (hasHypr) return _dispatchLua('hl.dsp.exec_cmd(${escapeLuaString(cmd)})');
      final uwsm = ctx.runner.which('uwsm-app');
      if (uwsm != null && await startDetached(uwsm, ['--', val])) return {'ok': true};
      final gtkLaunch = ctx.runner.which('gtk-launch');
      if (gtkLaunch != null && val.endsWith('.desktop') && await startDetached(gtkLaunch, ['--', p.basename(val)])) return {'ok': true};
      throw RouteError('failed', tr('Could not launch application'));
    }
    if (kind == 'omarchy_expr') {
      if (!isSafeOmarchyExpr(val)) throw RouteError('bad_params', 'action_value');
      if (!hasHypr) throw RouteError('unavailable', tr('hyprctl is missing'));
      if (val.startsWith('hl.dsp.')) return _dispatchLua(val);
      final wsMatch = RegExp(r'^o\.workspaces\.focus\((\d{1,2})\)$').firstMatch(val);
      if (wsMatch != null) return _dispatchLua('hl.dsp.focus({ workspace = "${wsMatch.group(1)}" })');
      final cmd = _omarchyExprToCommand(val);
      if (cmd != null) return _dispatchLua('hl.dsp.exec_cmd(${escapeLuaString(cmd)})');
      throw RouteError('unavailable', tr('This built-in action can only be tested via its key combination'));
    }
    throw RouteError('bad_params', 'action_kind');
  }

  /// `shortcuts.capture`: enter/leave the empty Hyprland capture submap.
  Future<Map<String, dynamic>> capture(Map<String, dynamic> params) async {
    final enabled = params['enabled'] == true;
    final nat = native;
    if (nat != null) return {'capturing': await nat.capture(enabled)};
    if (ctx.runner.which('hyprctl') == null) return {'capturing': false};
    if (enabled) {
      const enter = 'hl.dsp.submap("$captureSubmap")';
      var res = await ctx.runner.run(['hyprctl', 'dispatch', enter], timeout: const Duration(seconds: 2));
      if (!res.ok || res.stdout.trim() != 'ok') {
        await ctx.runner.run(['hyprctl', 'eval', captureLua], timeout: const Duration(seconds: 2));
        res = await ctx.runner.run(['hyprctl', 'dispatch', enter], timeout: const Duration(seconds: 2));
      }
      _capturing = res.ok && res.stdout.trim() == 'ok';
      return {'capturing': _capturing};
    }
    if (_capturing) {
      final cur = await ctx.runner.run(['hyprctl', 'submap'], timeout: const Duration(seconds: 2));
      if (cur.ok && cur.stdout.trim() == captureSubmap) {
        await ctx.runner.run(['hyprctl', 'dispatch', 'hl.dsp.submap("reset")'], timeout: const Duration(seconds: 2));
      }
      _capturing = false;
    }
    return {'capturing': false};
  }
}
