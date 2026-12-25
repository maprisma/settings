import 'translations.dart';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'animations.dart' show AnimationsService;
import 'bar_cosmic.dart' show atomicWrite, withStateLock;
import 'catalog_model.dart' show DesktopId;
import 'context.dart';
import 'dir_list.dart' show readTextCapped, refuseSymlink;
import 'effects.dart' show EffectsService;
import 'input.dart' show InputService;
import 'paths.dart' show appFolder;
import 'shortcuts.dart' show escapeLuaString;

/// The Hyprland settings the Manager's Displays, Input and Appearance (animations, cursor) pages change. They live in a
/// file of the Manager's own, `~/.config/hypr/hypr-manager.lua`, loaded last from hypr-user.lua (a
/// marked line) or, on Omarchy (no hypr-user.lua, a hyprland.lua), from the end of hyprland.lua, so
/// it overrides the user's config only where a value was set here. The values
/// are kept as JSON next to it (`maprisma-settings/hyprland.json`) and the Lua is made from them;
/// after a write Hyprland reloads its config.
final class HyprConfig {
  HyprConfig(this.ctx);
  final Ctx ctx;

  String get hyprDir => p.join(ctx.paths.config, 'hypr');
  String get luaFile => p.join(hyprDir, 'hypr-manager.lua');
  String get userFile => p.join(hyprDir, 'hypr-user.lua');
  String get mainFile => p.join(hyprDir, 'hyprland.lua');

  /// The file that loads hypr-manager.lua ([hyprHookFile]): hypr-user.lua when hyprland.lua loads
  /// it (Maprisma's Hyprland setup) or there is no hyprland.lua either (then it is made), else
  /// hyprland.lua (Omarchy, whose hyprland.lua loads no hypr-user.lua: one left there by an older
  /// version is never read, so the hook goes into hyprland.lua).
  String get hookFile => hyprHookFile(hyprDir) ?? userFile;
  String get stateFile => p.join(ctx.paths.config, appFolder, 'hyprland.json');

  static const requireLine = 'pcall(require, "hypr-manager") -- Maprisma Settings: Displays, Input devices, Animations (keep last)';

  /// The line for hyprland.lua (Omarchy): its module path has no ~/.config/hypr, and a required
  /// module would stay cached over `hyprctl reload`, so the file is run by its path.
  String get dofileLine => 'pcall(dofile, ${escapeLuaString(luaFile)}) -- Maprisma Settings: Displays, Input devices, Animations, Cursor (keep last)';

  void need() {
    if (ctx.desktop != DesktopId.hyprland) throw RouteError('unavailable', tr('Only on Hyprland; this desktop has its own settings'));
    if (ctx.runner.which('hyprctl') == null) throw RouteError('unavailable', tr('hyprctl is missing'));
  }

  /// The most hyprland.json / hypr-user.lua may hold to be read (real ones are a few KiB).
  static const maxFileBytes = 1024 * 1024;

  /// The stored values: {monitors: {name: {...}}, input: {key: value}, animations: {...}}. The file
  /// is ours but read as untrusted: only monitor entries that are maps, only the input options the
  /// page offers, and only finite numbers / strings / bools as values survive (the Lua is made
  /// from them). A FIFO, huge or unreadable file counts as none.
  Map<String, dynamic> read() {
    Map<String, dynamic> part(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    final empty = <String, dynamic>{'monitors': <String, dynamic>{}, 'input': <String, dynamic>{}, 'animations': <String, dynamic>{}};
    final text = readTextCapped(File(stateFile), maxBytes: maxFileBytes, followLinks: false);
    if (text == null) return empty;
    try {
      final v = jsonDecode(text);
      if (v is! Map<String, dynamic>) return empty;
      final monitors = <String, dynamic>{
        for (final e in part(v['monitors']).entries)
          if (e.value is Map) e.key: {for (final f in (e.value as Map).entries) if (_monitorField(f.key, f.value)) f.key as String: f.value},
      };
      final input = <String, dynamic>{
        for (final e in part(v['input']).entries)
          if (InputService.options.containsKey(e.key) && _plain(e.value)) e.key: e.value,
      };
      final cursor = cursorFrom(v['cursor']);
      final borderSize = borderSizeFrom(v['border_size']);
      final effects = EffectsService.clean(v['effects']);
      return {
        'monitors': monitors,
        'input': input,
        'animations': _tree(part(v['animations'])) as Map<String, dynamic>,
        'cursor': ?cursor,
        'border_size': ?borderSize,
        if (effects.isNotEmpty) 'effects': effects,
      };
    } on FormatException {
      // a broken file counts as none; the next write replaces it
    }
    return empty;
  }

  static int? borderSizeFrom(Object? v) => v is int && v >= 0 && v <= 16 ? v : null;

  /// The stored cursor (Appearance page) when it is a sane one: a theme name, a size, whether the
  /// theme has hyprcursor shapes too; else null.
  static Map<String, dynamic>? cursorFrom(Object? v) {
    if (v is! Map) return null;
    final theme = v['theme'], size = v['size'];
    if (theme is! String || !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+@ -]{0,99}$').hasMatch(theme)) return null;
    if (size is! int || size < 8 || size > 256) return null;
    return {'theme': theme, 'size': size, 'hyprcursor': v['hyprcursor'] == true};
  }

  /// [v] with only string keys and [_plain] values, maps nested at most 4 deep (the animations'
  /// groups and kept curves); anything else is dropped.
  static Object? _tree(Object? v, [int depth = 0]) => v is Map
      ? <String, dynamic>{
          if (depth < 4)
            for (final e in v.entries)
              if (e.key is String && (e.value is Map || _plain(e.value))) e.key as String: _tree(e.value, depth + 1),
        }
      : v;

  /// A stored monitor field of the type the pages and the Lua expect (others are dropped).
  static bool _monitorField(Object? k, Object? v) => switch (k) {
    'disabled' || 'hdr' => v is bool,
    'mode' || 'position' || 'mirror' => v is String,
    'scale' => v is num && v.isFinite,
    'transform' || 'vrr' => v is int,
    _ => false,
  };

  /// A value the Lua can carry: a string, a bool or a finite number (null for "unset").
  static bool _plain(Object? v) => v == null || v is String || v is bool || (v is num && v.isFinite);

  /// Runs a read-change-write of the stored values under the Manager's state lock (the one the
  /// Shortcuts page takes too: both write hypr-user.lua, and Maprisma Display stores through this
  /// file from its own process). Not re-entrant: one call around the whole change.
  Future<T> locked<T>(Future<T> Function() body) => withStateLock(ctx.paths, body);

  /// Saves [state], writes the Lua, makes sure [hookFile] loads it, and reloads Hyprland.
  /// The caller holds [locked]. Our files are replaced in place, never written through a symlink
  /// or into a FIFO/folder: all three are checked, and hypr-user.lua is read, before anything is
  /// written (so a failing hook leaves the other two files as they were).
  Future<Map<String, dynamic>> write(Map<String, dynamic> state) async {
    final hookFile = this.hookFile;
    for (final f in [stateFile, luaFile, hookFile]) {
      refuseSymlink(f);
      final t = FileSystemEntity.typeSync(f, followLinks: false);
      if (t != FileSystemEntityType.notFound && t != FileSystemEntityType.file) throw RouteError('refused', trf('Not a regular file or too large: {0}', [f]));
    }
    final hook = _hookText(hookFile);
    Directory(p.dirname(stateFile)).createSync(recursive: true);
    atomicWrite(stateFile, '${const JsonEncoder.withIndent('  ').convert(state)}\n');
    Directory(hyprDir).createSync(recursive: true);
    atomicWrite(luaFile, lua(state));
    if (hook != null) atomicWrite(hookFile, hook);
    final r = await ctx.runner.run(['hyprctl', 'reload'], timeout: const Duration(seconds: 10));
    return {'written': true, 'hooked': hook != null, 'reloaded': r.ok};
  }

  /// [file] (hypr-user.lua or hyprland.lua, see [hookFile]) with the marked line added at its end
  /// (hypr-user.lua is created when missing); null when a line loading hypr-manager is there
  /// already. Throws (before anything is written) when the file can't be read.
  String? _hookText(String file) {
    final f = File(file);
    String text;
    if (FileSystemEntity.typeSync(file, followLinks: false) == FileSystemEntityType.notFound) {
      text = '-- Personal Hyprland settings, loaded last (from hyprland.lua)\n';
    } else {
      // Opened without following a link and checked on the opened file (a swap after the checks in
      // [write] is refused, not read through).
      final t = readTextCapped(f, maxBytes: maxFileBytes, followLinks: false);
      if (t == null) throw RouteError('refused', trf('Not a regular file or too large: {0}', [file]));
      text = t;
    }
    if (loadsHyprManager(text)) return null;
    final line = file == userFile ? requireLine : dofileLine;
    return '${text.endsWith('\n') ? text : '$text\n'}\n$line\n';
  }

  /// A Lua literal: strings through [escapeLuaString] (control characters dropped), non-finite
  /// numbers and anything else as nil.
  static String _value(Object? v) => switch (v) {
    String s => escapeLuaString(s),
    bool b => '$b',
    num n when n.isFinite => '$n',
    _ => 'nil',
  };

  /// The Lua for [state]: one hl.monitor per changed monitor, one hl.config with the input, then
  /// the animations (AnimationsService.lua).
  static String lua(Map<String, dynamic> state) {
    final b = StringBuffer('-- Written by Maprisma Settings (Displays, Input devices, Animations, Cursor). Changes made here by hand\n-- are replaced on the next change in Maprisma Settings; remove a value there instead.\n');
    final monitors = (state['monitors'] as Map?) ?? const {};
    // Monitors set to follow HDR (Maprisma Display) read the shared choice of Super+H.
    if (monitors.values.any((m) => m is Map && m['hdr'] == true)) b.write(hdrPreamble);
    for (final MapEntry(:key, :value) in monitors.entries) {
      if (key is! String || value is! Map) continue;
      final m = value;
      b.writeln('hl.monitor({');
      b.writeln('    output = ${_value(key)},');
      for (final k in ['disabled', 'mode', 'position', 'scale', 'transform', 'vrr', 'mirror']) {
        if (m.containsKey(k)) b.writeln('    $k = ${_value(m[k])},');
      }
      if (m['hdr'] == true && m['disabled'] != true) {
        b.writeln('    bitdepth = hdr_on and 10 or 8,');
        b.writeln('    cm = hdr_on and "hdr" or "srgb",');
      }
      b.writeln('})');
    }
    final input = (state['input'] as Map?) ?? const {};
    // Only the options the page offers become Lua table keys (never a key from the file as such).
    // Omit empty accel_profile: Hyprland 0.57+ rejects accel_profile = "".
    final known = {
      for (final e in input.entries)
        if (e.key is String &&
            InputService.options.containsKey(e.key) &&
            !(e.key == 'accel_profile' && e.value == ''))
          e.key as String: e.value,
    };
    if (known.isNotEmpty) {
      final top = {for (final e in known.entries) if (!e.key.startsWith('touchpad.')) e.key: e.value};
      final pad = {for (final e in known.entries) if (e.key.startsWith('touchpad.')) e.key.substring(9): e.value};
      b.writeln('hl.config({');
      b.writeln('    input = {');
      for (final e in top.entries) {
        b.writeln('        ${e.key} = ${_value(e.value)},');
      }
      if (pad.isNotEmpty) {
        b.writeln('        touchpad = {');
        for (final e in pad.entries) {
          b.writeln('            ${e.key} = ${_value(e.value)},');
        }
        b.writeln('        },');
      }
      b.writeln('    },');
      b.writeln('})');
    }
    final animations = state['animations'];
    if (animations is Map<String, dynamic>) b.write(AnimationsService.lua(animations));
    b.write(EffectsService.renderLua(state['effects']));
    final borderSize = borderSizeFrom(state['border_size']);
    if (borderSize != null) {
      b.writeln('hl.config({');
      b.writeln('    general = {');
      b.writeln('        border_size = $borderSize,');
      b.writeln('    },');
      b.writeln('})');
    }
    // The cursor (Appearance page) for every app started from now on; hyprctl setcursor sets it live.
    final cursor = cursorFrom(state['cursor']);
    if (cursor != null) {
      final theme = escapeLuaString(cursor['theme'] as String), size = escapeLuaString('${cursor['size']}');
      b.writeln('hl.env("XCURSOR_THEME", $theme)');
      b.writeln('hl.env("XCURSOR_SIZE", $size)');
      if (cursor['hyprcursor'] == true) b.writeln('hl.env("HYPRCURSOR_THEME", $theme)');
      b.writeln('hl.env("HYPRCURSOR_SIZE", $size)');
    }
    return b.toString();
  }

  /// `hdr_on` from ~/.local/state/maprisma-hdr/hyprland ("on"/"off"), shared with Super+H
  /// (maprisma-hdr-toggle) and Maprisma Display.
  static const hdrPreamble = 'local hdr_on = false\n'
      'do\n'
      '    local state = (os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state")) .. "/maprisma-hdr/hyprland"\n'
      '    local f = io.open(state, "r")\n'
      '    if f then\n'
      '        hdr_on = (f:read("*l") or "") == "on"\n'
      '        f:close()\n'
      '    end\n'
      'end\n';

  /// `hyprctl getoption <key> -j`'s value (int, float, bool, str, css or custom), null when unknown.
  Future<Object?> option(String key) async {
    final r = await ctx.runner.run(['hyprctl', 'getoption', key, '-j'], timeout: const Duration(seconds: 5));
    if (!r.ok) return null;
    try {
      final v = jsonDecode(r.stdout);
      if (v is! Map) return null;
      for (final k in ['int', 'float', 'bool', 'str', 'css', 'custom']) {
        if (v.containsKey(k)) return v[k] == '[[EMPTY]]' ? '' : v[k];
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<dynamic> json(List<String> args) async {
    final r = await ctx.runner.run(['hyprctl', ...args, '-j'], timeout: const Duration(seconds: 5));
    if (!r.ok) throw RouteError('failed', r.stderr.trim().isEmpty ? trf('exit {0}', [r.code]) : r.stderr.trim().split('\n').first);
    try {
      return jsonDecode(r.stdout);
    } on FormatException {
      throw RouteError('failed', tr('hyprctl gave no readable answer'));
    }
  }
}

/// Whether [text] (hypr-user.lua or hyprland.lua) has a live line loading hypr-manager: our
/// require line (hypr-user.lua) or a dofile of hypr-manager.lua (hyprland.lua). A commented-out line
/// does not count, so the hook is added again then; a present one is never added twice.
bool loadsHyprManager(String text) {
  for (final raw in text.split('\n')) {
    final line = raw.trimLeft();
    if (line.startsWith('--')) continue;
    if (line.contains('require, "hypr-manager")') || line.contains('hypr-manager.lua")')) return true;
  }
  return false;
}

/// The file in [hyprDir] that takes the lines loading the Manager's own Lua (hypr-manager.lua, the
/// Shortcuts page's file): hypr-user.lua when it is there and hyprland.lua loads it (or there is no
/// hyprland.lua), hyprland.lua when there is one that loads no hypr-user.lua (Omarchy: a
/// hypr-user.lua made there by an older version is never read), null when neither file exists.
/// A link counts as there (and is refused by the writers). A hyprland.lua that can't be read
/// (too large, a FIFO) keeps the old choice, hypr-user.lua.
String? hyprHookFile(String hyprDir) {
  final user = p.join(hyprDir, 'hypr-user.lua'), main = p.join(hyprDir, 'hyprland.lua');
  bool there(String f) => FileSystemEntity.typeSync(f, followLinks: false) != FileSystemEntityType.notFound;
  final hasUser = there(user), hasMain = there(main);
  if (!hasMain) return hasUser ? user : null;
  if (!hasUser) return main;
  final text = readTextCapped(File(main), maxBytes: HyprConfig.maxFileBytes);
  if (text == null) return user;
  final loadsUser = text.split('\n').any((l) => !l.trimLeft().startsWith('--') && l.contains('hypr-user'));
  return loadsUser ? user : main;
}
