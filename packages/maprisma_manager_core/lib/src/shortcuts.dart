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

import 'bar_cosmic.dart' show atomicWrite;
import 'catalog.dart';
import 'context.dart';
import 'paths.dart' show appFolder;
import 'run.dart' show isExecutableFile;
import 'translations.dart';

const captureSubmap = 'maprisma-settings-capture';
const captureEscape = 'SUPER + Escape';
const captureLua =
    'hl.define_submap("$captureSubmap", function() hl.bind("$captureEscape", hl.dsp.submap("reset")) end)';

const shortcutsLuaName = 'maprisma-settings-shortcuts.lua';
const hookMarker = '-- maprisma-settings-shortcuts';
const hookLine =
    'pcall(dofile, os.getenv("HOME") .. "/.config/hypr/$shortcutsLuaName") $hookMarker';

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
final _quotedStringRe = RegExp(r'"(?:\\.|[^"\\])*"');

final _safeOmarchyExprs = <RegExp>[
  RegExp(r'^hl\.dsp\.[A-Za-z0-9_.]{1,64}\([^;\r\n]{0,200}\)$'),
  RegExp(r'^o\.workspaces\.[A-Za-z0-9_]{1,40}\([^;\r\n]{0,120}\)$'),
  RegExp(r'^o\.launch_terminal\(\)$'),
  RegExp(r'^o\.universal_paste$'),
  RegExp(
    r'^\{\s*(?:omarchy|menu|panel|ipc|audio|brightness|panel_at|tui|webapp|launch)\s*='
    r'\s*"[^"\\\r\n]{1,300}"(?:\s*,\s*focus\s*=\s*(?:true|false|"[^"\\\r\n]{1,120}"))?\s*\}$',
  ),
];

const _forbiddenExprTokens = ['os.', 'io.', 'dofile', 'loadfile', 'load(', 'require', ';', '\n', '\r', '--'];

final _bindRe = RegExp(r'\b(o\.(?:re)?bind(?:_toggle|_hold)?|hl\.bind)\(\s*"([^"]+)"\s*,\s*(?:"([^"]*)"|nil)\s*,\s*(.*)');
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
  'world clock', 'calendar', 'idle', 'hdr', 'settings',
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
  if (text.isEmpty || text.length > 360 || text.contains('\n') || text.contains('\r') || text.contains('\x00')) {
    return false;
  }
  final unquoted = text.replaceAll(_quotedStringRe, '""').toLowerCase();
  if (_forbiddenExprTokens.any(unquoted.contains)) return false;
  return _safeOmarchyExprs.any((rx) => rx.hasMatch(text));
}

String _cleanText(Object? value, {int limit = 120}) {
  if (value is! String) return '';
  final cleaned = value.replaceAll(_ctrlRe, ' ').split(RegExp(r'\s+')).where((s) => s.isNotEmpty).join(' ');
  return cleaned.length <= limit ? cleaned : cleaned.substring(0, limit);
}

String _cleanCmd(Object? value, {int limit = 512}) {
  if (value is! String) return '';
  final cleaned = value.replaceAll(_ctrlRe, '').trim();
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
  if (isSafeOmarchyExpr(expr)) return ('omarchy_expr', expr, summarizeShortcutAction('omarchy_expr', expr));
  if (expr.startsWith('hl.dsp.exec_cmd(') && expr.endsWith(')')) {
    final inner = _unquoteLua(expr.substring('hl.dsp.exec_cmd('.length, expr.length - 1));
    if (inner != null && inner.isNotEmpty) return ('command', inner, inner);
  }
  return ('builtin', expr, '');
}

(List<Map<String, dynamic>>, Set<String>) parseLuaBindings(
  String text,
  String filename, {
  bool expandOmarchyLoops = false,
}) {
  final binds = <Map<String, dynamic>>[];
  final unbinds = <String>{};

  for (final rawLine in text.split('\n')) {
    final code = _stripLuaComment(rawLine).trim();
    if (code.isEmpty) continue;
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
    if (desc.isEmpty && (dispatcher == '__lua' || dispatcher.startsWith('HL.Dispatcher') || dispatcher.startsWith('function:'))) {
      continue;
    }
    out.add({
      'combo': combo,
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
  ShortcutsService(this.ctx, this.startDetached);

  final Ctx ctx;
  final Future<bool> Function(String exe, [List<String> args]) startDetached;

  final List<(Map<String, dynamic>, String)> _undoStack = [];
  bool _capturing = false;
  int _seqCounter = 0;

  String get hyprDir => p.join(ctx.paths.config, 'hypr');
  String get luaFile => p.join(hyprDir, shortcutsLuaName);
  String get stateFile => p.join(ctx.paths.config, appFolder, 'shortcuts.json');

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

    for (final item in (raw['custom'] as List?) ?? const []) {
      if (item is! Map) continue;
      final combo = makeShortcutCombo((item['mods'] as List?) ?? const [], item['key'], then: item['then']);
      if (combo == null) continue;
      final kind = '${item['action_kind'] ?? 'command'}';
      if (!const ['command', 'launch', 'omarchy_expr'].contains(kind)) continue;
      final val = _cleanCmd(item['action_value']);
      if (val.isEmpty) continue;
      if (kind == 'omarchy_expr' && !isSafeOmarchyExpr(val)) continue;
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

    for (final item in (raw['overrides'] as List?) ?? const []) {
      if (item is! Map) continue;
      final orig = makeShortcutCombo((item['orig_mods'] as List?) ?? const [], item['orig_key'], allowMouse: true);
      final combo = makeShortcutCombo((item['mods'] as List?) ?? const [], item['key'], then: item['then']);
      if (orig == null || combo == null) continue;
      final kind = '${item['action_kind'] ?? 'command'}';
      if (!const ['command', 'launch', 'omarchy_expr'].contains(kind)) continue;
      final val = _cleanCmd(item['action_value']);
      if (val.isEmpty) continue;
      if (kind == 'omarchy_expr' && !isSafeOmarchyExpr(val)) continue;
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

    for (final item in (raw['disabled'] as List?) ?? const []) {
      if (item is! Map) continue;
      final combo = makeShortcutCombo((item['mods'] as List?) ?? const [], item['key'], allowMouse: true);
      if (combo == null) continue;
      final cat = '${item['category'] ?? 'originals'}';
      disabledOut.add({
        'mods': combo['mods'],
        'key': combo['key'],
        'description': _cleanText(item['description']).isEmpty ? shortcutComboLabel(combo) : _cleanText(item['description']),
        'source': _cleanText(item['source'], limit: 60),
        'category': (editableShortcutCategories.contains(cat) || cat == 'originals') ? cat : 'originals',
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
    final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.lua')).toList()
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
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) {
          final name = p.basename(f.path);
          return name.endsWith('.lua') && name != shortcutsLuaName && name != 'hyprland.lua';
        })
        .toList()
      ..sort((a, b) {
        final na = p.basename(a.path), nb = p.basename(b.path);
        final c = (orderHint[na] ?? 1).compareTo(orderHint[nb] ?? 1);
        return c != 0 ? c : na.compareTo(nb);
      });

    final binds = <Map<String, dynamic>>[];
    final unbinds = <String>{};
    for (final file in files) {
      final text = _readTextBounded(file);
      if (text == null) continue;
      final name = p.basename(file.path);
      final (fb, fu) = parseLuaBindings(text, name);
      for (final cid in fu) {
        binds.removeWhere((b) => shortcutComboId(b['combo'] as Map<String, dynamic>) == cid);
        unbinds.add(cid);
      }
      for (final b in fb) {
        unbinds.remove(shortcutComboId(b['combo'] as Map<String, dynamic>));
        final origin = name == 'simple-launcher-shortcuts.lua'
            ? 'app_manager'
            : (name == 'theme-manager-shortcuts.lua' ? 'theme_manager' : 'user');
        final srcLabel = name == 'simple-launcher-shortcuts.lua'
            ? 'App Manager'
            : (name == 'theme-manager-shortcuts.lua' ? 'Theme Manager' : name);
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
        'is_original': (ov['orig_source'] ?? 'Omarchy') == 'Omarchy',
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
        'action_kind': 'builtin',
        'action_value': '',
        'summary': '',
        'category': 'disabled',
        'orig_category': dis['category'] ?? 'originals',
        'replaces': '',
        'file': '',
        'can_rebind': false,
        'is_original': (dis['source'] ?? 'Omarchy') == 'Omarchy',
        'modified': true,
      });
    }

    final seenLive = <String>{};
    var idx = 0;
    if (liveOk && liveBinds.isNotEmpty) {
      for (final lb in liveBinds) {
        final combo = lb['combo'] as Map<String, dynamic>;
        final cid = shortcutComboId(combo);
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
        final origin = src != null ? '${src['origin']}' : 'omarchy';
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
                : (summary.isNotEmpty ? summary : shortcutComboLabel(rawCombo, keycodeMap)));
        final canRebind = const ['command', 'launch', 'omarchy_expr'].contains(actionKind) &&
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
          'is_original': origin == 'omarchy',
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
        final canRebind = const ['command', 'launch', 'omarchy_expr'].contains(actionKind) &&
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
          'is_original': src['origin'] == 'omarchy',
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
      'writable': ctx.desktop == DesktopId.hyprland || ctx.runner.which('hyprctl') != null,
      'liveOk': liveOk,
      'liveError': liveError,
      'canUndo': _undoStack.isNotEmpty,
      'undoLabel': _undoStack.isNotEmpty ? _undoStack.last.$2 : '',
      'keycodeMap': keycodeMap,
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
    final folders = dir.listSync().whereType<Directory>().toList()..sort((a, b) => a.path.compareTo(b.path));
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
      if (!_idRe.hasMatch(pid) || !seen.add(pid)) continue;
      final name = _cleanText(manifest['name'] ?? pid, limit: 100);
      final kinds = (manifest['kinds'] as List?)?.map((e) => '$e').toList() ?? const <String>[];

      // Executable `*-toggle` script (e.g. ai-agents-map-toggle, launcher-toggle, theme-toggle, chords-toggle)
      final toggles = folder
          .listSync(followLinks: false)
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
            if (d.trim().isNotEmpty) Directory(p.join(d.trim(), 'applications')),
        ];
    final seen = <String>{};
    final out = <Map<String, dynamic>>[];
    for (final dir in searchDirs) {
      if (!dir.existsSync()) continue;
      final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.desktop')).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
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
    final plugins = listOmarchyPluginTargets();
    final desktop = listDesktopApps();
    // Deduplicate desktop entries that already appear via Maprisma catalog (same name + com.maprisma.* id)
    final maprismaNames = {for (final m in maprisma) '${m['name']}'.toLowerCase()};
    final filteredDesktop = [
      for (final d in desktop)
        if (!('${d['desktop_id']}'.startsWith('com.maprisma.') && maprismaNames.contains('${d['name']}'.toLowerCase()))) d,
    ];
    final combined = [...maprisma, ...plugins, ...filteredDesktop];
    final builtins = [
      for (final a in builtinShortcutActions) Map<String, dynamic>.of(a),
      for (final m in maprisma)
        if (m['desktop_id'] == 'maprisma:$selfApp')
          {'id': 'maprisma_settings', 'label': m['name'], 'category': 'system', 'kind': m['action_kind'], 'value': m['action_value']},
    ];
    return {'apps': combined, 'builtins': builtins};
  }

  // --- Lua rendering, persistence & rollback -----------------------------------------------------

  String _dispatcherLua(String kind, String value) {
    if (kind == 'omarchy_expr' && isSafeOmarchyExpr(value)) return value.trim();
    if (kind == 'launch') return '{ launch = ${escapeLuaString(value)} }';
    return escapeLuaString(value);
  }

  String? _omarchyExprToCommand(String expr) {
    final text = expr.trim();
    if (text == 'o.launch_terminal()') return 'omarchy-launch-terminal';
    final m = RegExp(r'(omarchy|menu|panel|ipc|audio|brightness|panel_at|tui|webapp|launch)\s*=\s*"([^"]+)"').firstMatch(text);
    if (m == null) return null;
    final k = m.group(1)!, v = m.group(2)!;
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

  void _ensureHook() {
    // Prefer hypr-user.lua (Maprisma Hyprland setup) if present, else hyprland.lua (Omarchy).
    final hyprUser = File(p.join(hyprDir, 'hypr-user.lua'));
    final hyprMain = File(p.join(hyprDir, 'hyprland.lua'));
    final target = hyprUser.existsSync() ? hyprUser : (hyprMain.existsSync() ? hyprMain : null);
    if (target == null) return;
    if (FileSystemEntity.isLinkSync(target.path)) {
      throw RouteError('refused', trf('Refusing symlink: {0}', [target.path]));
    }
    final content = target.readAsStringSync();
    if (content.split('\n').any((l) => l.contains(hookMarker))) return;
    final sep = content.isEmpty || content.endsWith('\n') ? '' : '\n';
    atomicWrite(target.path, '$content$sep\n$hookLine\n');
  }

  Future<void> _saveAndApply(Map<String, dynamic> nextState, {String? undoLabel}) async {
    final before = loadState();
    final clean = normalizeState(nextState);
    final oldLua = File(luaFile).existsSync() ? File(luaFile).readAsStringSync() : null;
    final oldState = File(stateFile).existsSync() ? File(stateFile).readAsStringSync() : null;

    var errorsBefore = '';
    final hasHypr = ctx.runner.which('hyprctl') != null;
    if (hasHypr) {
      final pre = await ctx.runner.run(['hyprctl', 'configerrors'], timeout: const Duration(seconds: 5));
      if (pre.ok) errorsBefore = pre.stdout.trim();
    }

    Directory(hyprDir).createSync(recursive: true);
    atomicWrite(luaFile, renderLua(clean));
    _ensureHook();
    Directory(p.dirname(stateFile)).createSync(recursive: true);
    atomicWrite(stateFile, '${const JsonEncoder.withIndent('  ').convert(clean)}\n');

    if (hasHypr) {
      final reload = await ctx.runner.run(['hyprctl', 'reload'], timeout: const Duration(seconds: 10));
      final errs = await ctx.runner.run(['hyprctl', 'configerrors'], timeout: const Duration(seconds: 5));
      final errText = errs.ok ? errs.stdout.trim() : '';
      final bad = !reload.ok ||
          (errText.isNotEmpty && errText.toLowerCase() != 'no errors' && errText.toLowerCase() != 'none' && errText != errorsBefore);
      if (bad) {
        if (oldLua == null) {
          atomicWrite(luaFile, '');
        } else {
          atomicWrite(luaFile, oldLua);
        }
        if (oldState == null) {
          if (File(stateFile).existsSync()) File(stateFile).deleteSync();
        } else {
          atomicWrite(stateFile, oldState);
        }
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
    final mods = params[modsKey];
    if (mods is! List) throw RouteError('bad_params', modsKey);
    final combo = makeShortcutCombo(mods, params[keyName], then: allowThen ? params['then'] : null, allowMouse: allowMouse);
    if (combo == null) throw RouteError('bad_params', keyName);
    return combo;
  }

  Future<Map<String, dynamic>> add(Map<String, dynamic> params) async {
    final combo = _requireCombo(params);
    if ((combo['mods'] as List).isEmpty) throw RouteError('bad_params', tr('Choose at least one modifier key'));
    final kind = '${params['action_kind'] ?? 'command'}';
    if (!const ['command', 'launch', 'omarchy_expr'].contains(kind)) throw RouteError('bad_params', 'action_kind');
    final val = _cleanCmd(params['action_value']);
    if (val.isEmpty) throw RouteError('bad_params', 'action_value');
    if (kind == 'omarchy_expr' && !isSafeOmarchyExpr(val)) throw RouteError('bad_params', 'action_value');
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
  }

  Future<Map<String, dynamic>> update(Map<String, dynamic> params) async {
    final id = '${params['id'] ?? ''}';
    if (!_idRe.hasMatch(id)) throw RouteError('bad_params', 'id');
    final combo = _requireCombo(params);
    if ((combo['mods'] as List).isEmpty) throw RouteError('bad_params', tr('Choose at least one modifier key'));
    final kind = '${params['action_kind'] ?? 'command'}';
    if (!const ['command', 'launch', 'omarchy_expr'].contains(kind)) throw RouteError('bad_params', 'action_kind');
    final val = _cleanCmd(params['action_value']);
    if (val.isEmpty) throw RouteError('bad_params', 'action_value');
    if (kind == 'omarchy_expr' && !isSafeOmarchyExpr(val)) throw RouteError('bad_params', 'action_value');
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
  }

  Future<Map<String, dynamic>> rebind(Map<String, dynamic> params) async {
    final orig = _requireCombo(params, modsKey: 'orig_mods', keyName: 'orig_key', allowThen: false, allowMouse: true);
    final combo = _requireCombo(params);
    if ((combo['mods'] as List).isEmpty) throw RouteError('bad_params', tr('Choose at least one modifier key'));
    final kind = '${params['action_kind'] ?? ''}';
    if (!const ['command', 'launch', 'omarchy_expr'].contains(kind)) throw RouteError('bad_params', 'action_kind');
    final val = _cleanCmd(params['action_value']);
    if (val.isEmpty) throw RouteError('bad_params', 'action_value');
    if (kind == 'omarchy_expr' && !isSafeOmarchyExpr(val)) throw RouteError('bad_params', 'action_value');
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
      'orig_source': _cleanText(params['orig_source'], limit: 60).isEmpty ? 'Omarchy' : _cleanText(params['orig_source'], limit: 60),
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
  }

  Future<Map<String, dynamic>> remove(Map<String, dynamic> params) async {
    final id = '${params['id'] ?? ''}';
    if (!_idRe.hasMatch(id)) throw RouteError('bad_params', 'id');
    final state = loadState();
    (state['custom'] as List).removeWhere((c) => (c as Map)['id'] == id);
    await _saveAndApply(state, undoLabel: tr('Remove shortcut'));
    return get();
  }

  Future<Map<String, dynamic>> reset(Map<String, dynamic> params) async {
    final id = '${params['id'] ?? ''}';
    if (!_idRe.hasMatch(id)) throw RouteError('bad_params', 'id');
    final state = loadState();
    (state['overrides'] as List).removeWhere((o) => (o as Map)['id'] == id);
    await _saveAndApply(state, undoLabel: tr('Reset shortcut'));
    return get();
  }

  Future<Map<String, dynamic>> disable(Map<String, dynamic> params) async {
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
      disabled.add({
        'mods': combo['mods'],
        'key': combo['key'],
        'description': _cleanText(params['description']).isEmpty ? shortcutComboLabel(combo) : _cleanText(params['description']),
        'source': _cleanText(params['source'], limit: 60).isEmpty ? 'Omarchy' : _cleanText(params['source'], limit: 60),
        'category': (editableShortcutCategories.contains(cat) || cat == 'originals') ? cat : 'originals',
      });
    }
    await _saveAndApply(state, undoLabel: tr('Disable shortcut'));
    return get();
  }

  Future<Map<String, dynamic>> restore(Map<String, dynamic> params) async {
    final combo = _requireCombo(params, allowThen: false, allowMouse: true);
    final cid = shortcutComboId(combo);
    final state = loadState();
    (state['disabled'] as List).removeWhere((d) => shortcutComboId(d as Map<String, dynamic>) == cid);
    await _saveAndApply(state, undoLabel: tr('Restore shortcut'));
    return get();
  }

  Future<Map<String, dynamic>> undo() async {
    if (_undoStack.isEmpty) throw RouteError('unavailable', tr('Nothing to undo'));
    final (prevState, label) = _undoStack.removeLast();
    await _saveAndApply(prevState);
    return {...await get(), 'undone': label};
  }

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
      if (gtkLaunch != null && val.endsWith('.desktop') && await startDetached(gtkLaunch, [p.basename(val)])) return {'ok': true};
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
