import 'translations.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_core_kit/desktop.dart' show kdeIniValue, ronField;
import 'package:path/path.dart' as p;

import 'ai/posix.dart' show Posix;
import 'bar_cosmic.dart' show atomicWrite;
import 'catalog_model.dart' show DesktopId;
import 'context.dart';
import 'desktop_look.dart' show forgetDesktopFonts;
import 'dir_list.dart' show readTextCapped;
import 'hypr_config.dart';
import 'run.dart';

/// Starts a program detached (a visible terminal for a package install).
typedef StartDetached = Future<bool> Function(String exe, [List<String> args]);

/// One terminal whose font size the Text size group sets: its program, its config (under
/// XDG_CONFIG_HOME) and the name shown.
typedef TerminalKind = ({String id, String name, String file});

/// One Nerd Font of Omarchy's own Install › Style › Font menu.
typedef NerdFont = ({String id, String label, String name, String package, String family});

/// The Appearance page's fonts, text size, text rendering, CJK glyph forms, cursor and (on
/// Omarchy) the shell's text colour (`appearance.*`). Nothing is kept twice: every value is read
/// back from where the desktop keeps it, and written with the same keys Maprisma Theme uses for
/// fonts, so the two apps never fight:
///
/// * GTK desktops (Hyprland, GNOME and others): `org.gnome.desktop.interface` (font-name,
///   document-font-name, monospace-font-name, text-scaling-factor, font-antialiasing,
///   font-hinting, font-rgba-order, cursor-theme, cursor-size); an existing `gtk-font-name=` line
///   of GTK's settings.ini and foot.ini's font follow, as in Maprisma Theme.
/// * Omarchy: the monospace font through `omarchy font set` (terminals, bar, lock screen …),
///   the Nerd Fonts of its menu through `omarchy install font` (a visible terminal), the text size
///   through `omarchy display text size`, CJK glyph forms through `omarchy font cjk`, the shell's
///   text colour in its machine-level override `~/.config/omarchy/shell.toml`.
/// * KDE Plasma: kdeglobals [General] font / fixed and Xft* (kwriteconfig6), kcminputrc [Mouse]
///   cursorTheme / cursorSize and plasma-apply-cursortheme.
/// * COSMIC: CosmicTk's interface_font and monospace_font (as Maprisma Theme writes them).
/// * Everywhere: one fontconfig file of its own for the text rendering
///   (`conf.d/80-maprisma-settings-rendering.conf`, marked, removed by Reset), and the font size
///   of the terminals whose config is there (Alacritty, Ghostty, Kitty, Foot).
///
/// On Hyprland the cursor is set live (`hyprctl setcursor`) and kept as XCURSOR_* / HYPRCURSOR_*
/// in the Manager's hypr-manager.lua (HyprConfig). Every command runs with a fixed argv (no
/// shell); families must be in fc-list's answer, sizes are clamped.
final class AppearanceFontsService {
  AppearanceFontsService(this.ctx, this.startDetached) : hypr = HyprConfig(ctx);
  final Ctx ctx;
  final HyprConfig hypr;
  final StartDetached startDetached;

  static const schema = 'org.gnome.desktop.interface';

  /// The Nerd Fonts Omarchy's menu offers (default/omarchy/omarchy-menu.jsonc, install.style.font.*),
  /// with the arguments it passes to `omarchy install font`.
  static const nerdFonts = <NerdFont>[
    (id: 'cascadia', label: 'Cascadia Mono', name: 'Cascadia Mono', package: 'ttf-cascadia-mono-nerd', family: 'CaskaydiaMono Nerd Font'),
    (id: 'meslo', label: 'Meslo LG Mono', name: 'Meslo LG Mono', package: 'ttf-meslo-nerd', family: 'MesloLGL Nerd Font'),
    (id: 'fira', label: 'Fira Code', name: 'Fira Code', package: 'ttf-firacode-nerd', family: 'FiraCode Nerd Font'),
    (id: 'victor', label: 'Victor Code', name: 'Victor Code', package: 'ttf-victor-mono-nerd', family: 'VictorMono Nerd Font'),
    (id: 'bitstream', label: 'Bitstream Vera Mono', name: 'Bitstream Vera Code', package: 'ttf-bitstream-vera-mono-nerd', family: 'BitstromWera Nerd Font'),
    (id: 'iosevka', label: 'Iosevka', name: 'Iosevka', package: 'ttf-iosevka-nerd', family: 'Iosevka Nerd Font Mono'),
  ];

  /// Omarchy's default monospace font (its terminal configs and fontconfig default).
  static const omarchyMono = 'JetBrainsMono Nerd Font';

  static const terminals = <TerminalKind>[
    (id: 'alacritty', name: 'Alacritty', file: 'alacritty/alacritty.toml'),
    (id: 'ghostty', name: 'Ghostty', file: 'ghostty/config'),
    (id: 'kitty', name: 'Kitty', file: 'kitty/kitty.conf'),
    (id: 'foot', name: 'Foot', file: 'foot/foot.ini'),
  ];

  static const antialiasModes = ['none', 'grayscale', 'subpixel'];
  static const hintingModes = ['none', 'slight', 'medium', 'full'];
  static const rgbaOrders = ['rgb', 'bgr', 'vrgb', 'vbgr'];
  static const cjkForms = ['default', 'jp', 'kr', 'sc', 'tc', 'hk'];
  static const textScales = [1.0, 1.1, 1.25, 1.5];
  static const cursorSizes = [24, 32, 48, 64];

  /// The shell surfaces whose `text` colour the Omarchy shell text colour sets.
  static const shellTextSections = ['bar', 'popups', 'tooltip', 'notifications', 'launcher', 'menu'];
  static const shellMarker = '# maprisma-settings';

  static const minFontSize = 6.0, maxFontSize = 72.0;
  static const minScale = 0.5, maxScale = 3.0;
  static const minCursor = 16, maxCursor = 128;
  static const minOmarchyText = 9, maxOmarchyText = 20;

  static const _maxConfigBytes = 1024 * 1024;
  static final _cursorName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+@ -]{0,99}$');
  static final _hex = RegExp(r'^#[0-9a-fA-F]{6}$');
  static final _control = RegExp(r'[\x00-\x1f\x7f]');

  /// A font family name that may become an argument or a config value: no control characters, not
  /// starting with "-" (an option to kwriteconfig6 / omarchy), at most 99 characters.
  static bool saneFamily(String f) => f.isNotEmpty && f.length < 100 && !f.startsWith('-') && !f.contains(_control);

  // ---------------------------------------------------------------- the desktop

  bool get _gtkDesktop => ctx.desktop == DesktopId.hyprland || ctx.desktop == DesktopId.other;
  bool get _kde => ctx.desktop == DesktopId.kde;
  bool get _cosmic => ctx.desktop == DesktopId.cosmic;
  bool get _hyprland => ctx.desktop == DesktopId.hyprland && ctx.runner.which('hyprctl') != null;
  bool get omarchy => ctx.desktop == DesktopId.hyprland && ctx.runner.which('omarchy') != null;
  bool get _hasGsettings => _gtkDesktop && ctx.runner.which('gsettings') != null;

  String get kdeglobals => p.join(ctx.paths.config, 'kdeglobals');
  String get kcminputrc => p.join(ctx.paths.config, 'kcminputrc');
  String get cosmicTk => p.join(ctx.paths.config, 'cosmic', 'com.system76.CosmicTk', 'v1');
  String get renderingFile => p.join(ctx.paths.config, 'fontconfig', 'conf.d', '80-maprisma-settings-rendering.conf');
  String get omarchyShellToml => p.join(ctx.paths.config, 'omarchy', 'shell.toml');
  String get _omarchyPath => ctx.environment['OMARCHY_PATH'] ?? ctx.paths.sys('/usr/share/omarchy');

  Future<void> _queue = Future.value();

  /// One change at a time (each reads, writes and asks the desktop again).
  Future<T> _serial<T>(Future<T> Function() f) {
    final run = _queue.then((_) => f());
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<RunResult> _run(List<String> argv, {Duration timeout = const Duration(seconds: 10)}) => ctx.runner.run(argv, timeout: timeout);

  /// [argv]'s stdout; a refusal with its last stderr line when it fails.
  Future<String> _must(List<String> argv, {Duration timeout = const Duration(seconds: 10)}) async {
    if (ctx.runner.which(argv.first) == null) throw RouteError('unavailable', trf('{0} is missing', [argv.first]));
    final r = await _run(argv, timeout: timeout);
    if (!r.ok) {
      final why = r.stderr.trim().split('\n').where((l) => l.trim().isNotEmpty).lastOrNull ?? r.stdout.trim().split('\n').lastOrNull ?? '';
      throw RouteError(r.code == 124 ? 'timeout' : 'failed', '${argv.take(argv.first == 'omarchy' ? 3 : 1).join(' ')}: ${why.isEmpty ? trf('exit {0}', [r.code]) : why}');
    }
    return r.stdout;
  }

  // ---------------------------------------------------------------- gsettings

  /// A GVariant text string literal (gsettings parses its value argument).
  static String gvString(String s) => "'${s.replaceAll(r'\', r'\\').replaceAll("'", r"\'")}'";

  /// gsettings' printed value: strings unquoted, numbers without their type prefix.
  static String? gvParse(String out) {
    var v = out.trim();
    if (v.isEmpty) return null;
    v = v.replaceFirst(RegExp(r'^(u?int32|int64|uint64|double|byte)\s+'), '');
    if (v.length >= 2 && ((v.startsWith("'") && v.endsWith("'")) || (v.startsWith('"') && v.endsWith('"')))) {
      v = v.substring(1, v.length - 1).replaceAll(r"\'", "'").replaceAll(r'\"', '"').replaceAll(r'\\', r'\');
    }
    // Never a line break or other control character into a file or an argument.
    return v.replaceAll(_control, '');
  }

  Future<String?> _gget(String key) async {
    final r = await _run(['gsettings', 'get', schema, key], timeout: const Duration(seconds: 5));
    return r.ok ? gvParse(r.stdout) : null;
  }

  Future<void> _gset(String key, String gvariant) => _must(['gsettings', 'set', schema, key, gvariant]);
  Future<void> _greset(String key) => _must(['gsettings', 'reset', schema, key]);

  // ---------------------------------------------------------------- font names

  /// [s] as a finite number, else null: `double.tryParse` reads "NaN", "Infinity" and a long run of
  /// digits as non-finite numbers, which no JSON answer (and no config file) can carry.
  static double? finite(String? s) {
    final v = double.tryParse(s ?? '');
    return v != null && v.isFinite ? v : null;
  }

  static String num2(num v) {
    final d = v.toDouble();
    return d == d.roundToDouble() ? d.toStringAsFixed(0) : '${double.parse(d.toStringAsFixed(1))}';
  }

  /// A Pango font ("Noto Sans 11", "Hack, 10", "Cantarell Bold 11") as (family with styles, size).
  static (String, double?) splitPango(String font) {
    final m = RegExp(r'^(.*?),?\s+(\d+(?:\.\d+)?)$').firstMatch(font.trim());
    if (m == null) return (font.trim(), null);
    return (m.group(1)!.trim(), finite(m.group(2)));
  }

  static String pango(String family, double? size) => size == null ? family : '$family ${num2(size)}';

  /// A Qt font string's family and point size ("Noto Sans,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1").
  static (String?, double?) splitQfont(String? value) {
    if (value == null || value.trim().isEmpty) return (null, null);
    final parts = value.split(',');
    return (parts.first.trim().isEmpty ? null : parts.first.trim(), parts.length > 1 ? finite(parts[1].trim()) : null);
  }

  /// [old] with its family and/or point size replaced (KDE's default font when there is none).
  static String qfontWith(String? old, {String? family, double? size, required String fallback}) {
    var parts = (old ?? '').split(',');
    if (parts.length < 2) parts = fallback.split(',');
    if (family != null) parts[0] = family;
    if (size != null) parts[1] = num2(size);
    return parts.join(',');
  }

  static const _kdeFont = 'Noto Sans,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1';
  static const _kdeFixed = 'Hack,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1';

  /// KDE's other interface fonts that follow the interface font's family when they had it (as
  /// System Settings' "Adjust All Fonts" and Maprisma Theme do).
  static const _kdeFollowers = [('General', 'menuFont'), ('General', 'toolBarFont'), ('WM', 'activeFont')];

  String _read(String path) => readTextCapped(File(path), maxBytes: _maxConfigBytes) ?? '';

  /// A RON string literal.
  static String ronString(String s) => '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';

  String? _cosmicFamily(String key) {
    for (final f in [p.join(cosmicTk, key), ctx.paths.sys('/usr/share/cosmic/com.system76.CosmicTk/v1/$key')]) {
      final t = readTextCapped(File(f), maxBytes: 8192);
      if (t == null) continue;
      final v = ronField(t, 'family')?.trim();
      if (v == null) continue;
      return v.length >= 2 && v.startsWith('"') && v.endsWith('"') ? v.substring(1, v.length - 1).replaceAll(r'\"', '"') : v;
    }
    return null;
  }

  /// Only the family changes; weight, stretch and style stay (Maprisma Theme's way).
  void _setCosmicFamily(String key, String family) {
    final path = p.join(cosmicTk, key);
    final old = readTextCapped(File(path), maxBytes: 8192);
    final text = old != null && RegExp(r'family\s*:').hasMatch(old)
        ? old.replaceFirst(RegExp(r'family\s*:\s*"(?:[^"\\]|\\.)*"'), 'family: ${ronString(family)}')
        : '(\n    family: ${ronString(family)},\n    weight: Normal,\n    stretch: Normal,\n    style: Normal,\n)';
    atomicWrite(path, text);
  }

  Future<void> _kwrite(String file, String group, String key, String? value) =>
      // "--" ends the options: a value starting with "-" stays a value.
      _must(['kwriteconfig6', '--file', file, '--group', group, '--key', key, if (value == null) '--delete' else ...['--', value]]);

  Future<void> _kdeNotify(int type) async {
    if (ctx.runner.which('dbus-send') == null) return;
    await _run(['dbus-send', '--session', '--type=signal', '/KGlobalSettings', 'org.kde.KGlobalSettings.notifyChange', 'int32:$type', 'int32:0']);
  }

  // ---------------------------------------------------------------- font families

  ({DateTime at, List<String> all, List<String> mono})? _families;

  /// fc-list's families (first name of each), and the monospace ones (Omarchy: `omarchy font
  /// list`, which leaves out emoji and its own icon font), cached for a minute.
  Future<({List<String> all, List<String> mono})> families() async {
    final c = _families;
    if (c != null && ctx.clock().difference(c.at).abs() < const Duration(minutes: 1)) return (all: c.all, mono: c.mono);
    Future<List<String>> list(List<String> argv) async {
      if (ctx.runner.which(argv.first) == null) return const [];
      final r = await _run(argv, timeout: const Duration(seconds: 10));
      if (!r.ok) return const [];
      final set = <String>{};
      for (final line in const LineSplitter().convert(r.stdout)) {
        final first = line.split(',').first.trim();
        if (saneFamily(first)) set.add(first);
      }
      return set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    }

    final all = await list(['fc-list', ':', 'family']);
    final mono = omarchy ? await list(['omarchy', 'font', 'list']) : await list(['fc-list', ':spacing=mono', 'family']);
    _families = (at: ctx.clock(), all: all, mono: mono);
    return (all: all, mono: mono);
  }

  void _forgetFamilies() => _families = null;

  // ---------------------------------------------------------------- terminals

  String _terminalFile(TerminalKind t) => p.join(ctx.paths.config, t.file);

  /// The terminals that are installed and have their config file.
  List<TerminalKind> installedTerminals() => [
    for (final t in terminals)
      if (ctx.runner.which(t.id) != null && FileSystemEntity.isFileSync(_terminalFile(t))) t,
  ];

  static double? terminalSize(String id, String text) => switch (id) {
    'alacritty' => alacrittySize(text),
    'ghostty' => _lastKeyValue(text, RegExp(r'^\s*font-size\s*=\s*([0-9.]+)\s*$')),
    'kitty' => _lastKeyValue(text, RegExp(r'^\s*font_size\s+([0-9.]+)\s*$')),
    'foot' => footSize(text),
    _ => null,
  };

  static String terminalWithSize(String id, String text, double? size) => switch (id) {
    'alacritty' => alacrittyWithSize(text, size),
    'ghostty' => _keyLines(text, RegExp(r'^\s*font-size\s*='), size == null ? null : 'font-size = ${num2(size)}'),
    'kitty' => _keyLines(text, RegExp(r'^\s*font_size(\s|$)'), size == null ? null : 'font_size ${size.toStringAsFixed(1)}'),
    'foot' => footWithSize(text, size),
    _ => text,
  };

  static double? _lastKeyValue(String text, RegExp re) {
    double? v;
    for (final line in const LineSplitter().convert(text)) {
      final m = re.firstMatch(line);
      if (m != null) v = finite(m.group(1)) ?? v;
    }
    return v;
  }

  /// Every line matching [re] set to [line] (taken out for null); appended when there is none.
  static String _keyLines(String text, RegExp re, String? line) {
    final lines = const LineSplitter().convert(text);
    final out = <String>[];
    var found = false;
    for (final l in lines) {
      if (re.hasMatch(l)) {
        found = true;
        if (line != null) out.add(line);
      } else {
        out.add(l);
      }
    }
    if (!found && line != null) {
      if (out.isNotEmpty && out.last.trim().isNotEmpty) out.add('');
      out.add(line);
    }
    return '${out.join('\n')}\n';
  }

  /// Alacritty's `size` in its [font] table (or a top-level `font.size`).
  static double? alacrittySize(String text) {
    String section = '';
    double? v;
    for (final line in const LineSplitter().convert(text)) {
      final t = line.trim();
      if (t.startsWith('[')) {
        section = t.replaceAll(RegExp(r'\s*#.*$'), '');
        continue;
      }
      final m = (section == '[font]' ? RegExp(r'^size\s*=\s*([0-9.]+)') : section.isEmpty ? RegExp(r'^font\.size\s*=\s*([0-9.]+)') : null)?.firstMatch(t);
      if (m != null) v = finite(m.group(1)) ?? v;
    }
    return v;
  }

  static String alacrittyWithSize(String text, double? size) {
    final lines = const LineSplitter().convert(text);
    final out = <String>[];
    var section = '';
    var fontAt = -1;
    var done = false;
    for (final line in lines) {
      final t = line.trim();
      if (t.startsWith('[')) {
        section = t.replaceAll(RegExp(r'\s*#.*$'), '');
        out.add(line);
        if (section == '[font]') fontAt = out.length;
        continue;
      }
      final isSize = (section == '[font]' && RegExp(r'^size\s*=').hasMatch(t)) || (section.isEmpty && RegExp(r'^font\.size\s*=').hasMatch(t));
      if (isSize) {
        if (size != null && !done) out.add(section.isEmpty ? 'font.size = ${num2(size)}' : 'size = ${num2(size)}');
        done = done || size != null;
        continue;
      }
      out.add(line);
    }
    if (size != null && !done) {
      if (fontAt >= 0) {
        out.insert(fontAt, 'size = ${num2(size)}');
      } else {
        if (out.isNotEmpty && out.last.trim().isNotEmpty) out.add('');
        out
          ..add('[font]')
          ..add('size = ${num2(size)}');
      }
    }
    return '${out.join('\n')}\n';
  }

  /// foot.ini's main-section `font=Family:size=N[,fallback…]`: the primary font's size.
  static double? footSize(String text) {
    for (final line in const LineSplitter().convert(text)) {
      if (line.trimLeft().startsWith('[')) break;
      final m = RegExp(r'^\s*font\s*=\s*([^,]*)').firstMatch(line);
      if (m != null) return finite(RegExp(r':size=([0-9.]+)').firstMatch(m.group(1)!)?.group(1));
    }
    return null;
  }

  static String footWithSize(String text, double? size) {
    final lines = const LineSplitter().convert(text);
    var main = lines.length;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].trimLeft().startsWith('[')) {
        main = i;
        break;
      }
      final m = RegExp(r'^(\s*font\s*=\s*)([^,]*)(.*)$').firstMatch(lines[i]);
      if (m == null) continue;
      var primary = m.group(2)!.trimRight().replaceAll(RegExp(r':size=[0-9.]+'), '');
      if (size != null) primary = '$primary:size=${num2(size)}';
      lines[i] = '${m.group(1)}$primary${m.group(3)}';
      return '${lines.join('\n')}\n';
    }
    if (size == null) return text;
    lines.insert(main, 'font=monospace:size=${num2(size)}');
    return '${lines.join('\n')}\n';
  }

  /// Replaces [path]'s text (following a symlink to the file it names, as Omarchy's own scripts
  /// do) atomically, keeping its permissions.
  Future<void> _replaceConfig(String path, String Function(String) change) async {
    final String real;
    try {
      real = File(path).resolveSymbolicLinksSync();
    } on FileSystemException {
      throw RouteError('refused', trf('Not a regular file or too large: {0}', [path]));
    }
    final text = readTextCapped(File(real), maxBytes: _maxConfigBytes);
    if (text == null) throw RouteError('refused', trf('Not a regular file or too large: {0}', [path]));
    final next = change(text);
    if (next == text) return;
    final st = File(real).statSync();
    if (st.type != FileSystemEntityType.file) throw RouteError('refused', trf('Not a regular file or too large: {0}', [path]));
    try {
      // A new temporary file of an unguessable name, created exclusively with the old mode.
      atomicWrite(real, next, mode: st.mode & 0x1ff);
    } on FileSystemException catch (e) {
      throw RouteError('failed', e.message);
    }
  }

  Future<void> _reloadTerminal(String id) async {
    if (ctx.runner.which('pkill') == null) return;
    // Omarchy's own signals: Kitty reloads on USR1, Ghostty on USR2; Alacritty watches its file.
    if (id == 'kitty') await _run(['pkill', '-USR1', '-x', 'kitty']);
    if (id == 'ghostty') await _run(['pkill', '-USR2', '-x', 'ghostty']);
  }

  Future<void> _setTerminal(TerminalKind t, double? size) async {
    await _replaceConfig(_terminalFile(t), (text) => terminalWithSize(t.id, text, size));
    await _reloadTerminal(t.id);
  }

  /// The size Omarchy ships for [t] (its default config), or null.
  double? _omarchyTerminalDefault(TerminalKind t) {
    final text = readTextCapped(File(p.join(_omarchyPath, 'config', t.file)), maxBytes: _maxConfigBytes);
    final v = text == null ? null : terminalSize(t.id, text);
    return v != null && v >= minFontSize && v <= maxFontSize ? v : null;
  }

  // ---------------------------------------------------------------- rendering

  static const renderingMarker = '<!-- maprisma-settings: text rendering';

  /// Our fontconfig file for [antialias] / [hinting] / [rgba]; the first comment carries the
  /// values (and marks the file as ours).
  static String renderingConf(String antialias, String hinting, String rgba) {
    final b = StringBuffer()
      ..writeln('<?xml version="1.0"?>')
      ..writeln('<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">')
      ..writeln('$renderingMarker antialias=$antialias hinting=$hinting rgba=$rgba -->')
      ..writeln('<!-- Written by Maprisma Settings (Appearance › Text rendering); "Reset" there removes this file. -->')
      ..writeln('<fontconfig>')
      ..writeln('  <match target="font">')
      ..writeln('    <edit name="antialias" mode="assign"><bool>${antialias != 'none'}</bool></edit>')
      ..writeln('    <edit name="hinting" mode="assign"><bool>${hinting != 'none'}</bool></edit>')
      ..writeln('    <edit name="hintstyle" mode="assign"><const>hint$hinting</const></edit>')
      ..writeln('    <edit name="rgba" mode="assign"><const>${antialias == 'subpixel' ? rgba : 'none'}</const></edit>');
    if (antialias == 'subpixel') b.writeln('    <edit name="lcdfilter" mode="assign"><const>lcddefault</const></edit>');
    b
      ..writeln('  </match>')
      ..writeln('</fontconfig>');
    return b.toString();
  }

  static Map<String, String>? parseRenderingConf(String text) {
    final line = text.split('\n').firstWhere((l) => l.startsWith(renderingMarker), orElse: () => '');
    if (line.isEmpty) return null;
    String? v(String k) => RegExp('$k=([a-z]+)').firstMatch(line)?.group(1);
    final a = v('antialias'), h = v('hinting'), r = v('rgba');
    if (!antialiasModes.contains(a) || !hintingModes.contains(h) || !rgbaOrders.contains(r)) return null;
    return {'antialias': a!, 'hinting': h!, 'rgba': r!};
  }

  /// Our rendering file's values; null when there is none. Throws when the file is there but not
  /// ours (or not a plain file): it is never replaced or removed then.
  Map<String, String>? _ownRendering() {
    final t = FileSystemEntity.typeSync(renderingFile, followLinks: false);
    if (t == FileSystemEntityType.notFound) return null;
    final text = t == FileSystemEntityType.file ? readTextCapped(File(renderingFile), maxBytes: 64 * 1024) : null;
    final v = text == null ? null : parseRenderingConf(text);
    if (v == null) throw RouteError('refused', trf('{0} is not Maprisma Settings\' file; it is left alone', [renderingFile]));
    return v;
  }

  Future<Map<String, String>> _rendering({required bool gtk}) async {
    try {
      final own = _ownRendering();
      if (own != null) return own;
    } on RouteError {
      // someone else's file: show the desktop's values
    }
    if (gtk) {
      final a = await _gget('font-antialiasing'), h = await _gget('font-hinting'), r = await _gget('font-rgba-order');
      return {
        'antialias': a == 'rgba' ? 'subpixel' : (antialiasModes.contains(a) ? a! : 'grayscale'),
        'hinting': hintingModes.contains(h) ? h! : 'slight',
        'rgba': rgbaOrders.contains(r) ? r! : 'rgb',
      };
    }
    if (_kde) {
      final text = _read(kdeglobals);
      final aa = kdeIniValue(text, 'General', 'XftAntialias');
      final sub = kdeIniValue(text, 'General', 'XftSubPixel');
      final hint = kdeIniValue(text, 'General', 'XftHintStyle')?.replaceFirst('hint', '');
      return {
        'antialias': aa == 'false' ? 'none' : (rgbaOrders.contains(sub) ? 'subpixel' : 'grayscale'),
        'hinting': hintingModes.contains(hint) ? hint! : 'slight',
        'rgba': rgbaOrders.contains(sub) ? sub! : 'rgb',
      };
    }
    return {'antialias': 'grayscale', 'hinting': 'slight', 'rgba': 'rgb'};
  }

  // ---------------------------------------------------------------- cursor

  /// Installed cursor themes: icon theme folders with a cursors/ folder.
  List<String> cursorThemes() {
    final names = <String>{};
    for (final base in [
      p.join(ctx.paths.data, 'icons'),
      p.join(ctx.paths.home, '.icons'),
      ctx.paths.sys('/usr/local/share/icons'),
      ctx.paths.sys('/usr/share/icons'),
    ]) {
      try {
        var n = 0;
        for (final e in Directory(base).listSync()) {
          if (++n > 1000) break;
          final name = p.basename(e.path);
          if (_cursorName.hasMatch(name) && Directory(p.join(e.path, 'cursors')).existsSync()) names.add(name);
        }
      } on FileSystemException {
        continue;
      }
    }
    return names.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  /// A cursor theme that ships hyprcursor shapes (Hyprland's own format) too.
  bool _hyprcursorTheme(String name) {
    if (!_cursorName.hasMatch(name)) return false;
    for (final base in [p.join(ctx.paths.data, 'icons'), p.join(ctx.paths.home, '.icons'), ctx.paths.sys('/usr/local/share/icons'), ctx.paths.sys('/usr/share/icons')]) {
      if (File(p.join(base, name, 'manifest.hl')).existsSync() || File(p.join(base, name, 'manifest.toml')).existsSync()) return true;
    }
    return false;
  }

  /// The cursor now. Every source (kcminputrc, gsettings, the environment) is untrusted: a theme
  /// that is not a plain name (an option, a path, empty) and a size out of 8–256 are not taken, so
  /// neither reaches hyprctl, plasma-apply-cursortheme, a path or hyprland.json.
  Future<({String theme, int size})> _cursor({required bool gtk}) async {
    String? name(String? t) => t != null && _cursorName.hasMatch(t) ? t : null;
    int? px(String? s) {
      final v = int.tryParse(s ?? '');
      return v != null && v >= 8 && v <= 256 ? v : null;
    }

    if (_kde) {
      final text = _read(kcminputrc);
      return (theme: name(kdeIniValue(text, 'Mouse', 'cursorTheme')) ?? 'breeze_cursors', size: px(kdeIniValue(text, 'Mouse', 'cursorSize')) ?? 24);
    }
    if (_hyprland) {
      final c = HyprConfig.cursorFrom(hypr.read()['cursor']);
      if (c != null) return (theme: c['theme'] as String, size: c['size'] as int);
    }
    final envTheme = name(ctx.environment['XCURSOR_THEME']), envSize = px(ctx.environment['XCURSOR_SIZE']);
    if (gtk) {
      final t = name(await _gget('cursor-theme')), s = px(await _gget('cursor-size'));
      if (t != null) return (theme: t, size: s ?? envSize ?? 24);
    }
    return (theme: envTheme ?? 'default', size: envSize ?? 24);
  }

  // ---------------------------------------------------------------- Omarchy shell.toml

  /// [text] (TOML) with [key] of [section] set to [line] (the whole line), taken out for null
  /// ([onlyMarked]: only lines carrying our marker); a missing section is appended.
  static String tomlSet(String text, String section, String key, String? line, {bool onlyMarked = false}) {
    final lines = text.isEmpty ? <String>[] : const LineSplitter().convert(text);
    final header = RegExp(r'^\s*\[([A-Za-z0-9_.-]+)\]\s*(#.*)?$');
    final keyRe = RegExp('^\\s*${RegExp.escape(key)}\\s*=');
    var inSection = false, sectionEnd = -1, done = false, seen = false;
    final out = <String>[];
    for (final l in lines) {
      final h = header.firstMatch(l);
      if (h != null) {
        if (inSection) sectionEnd = out.length;
        inSection = h.group(1) == section;
        seen = seen || inSection;
        out.add(l);
        continue;
      }
      if (inSection && keyRe.hasMatch(l) && (!onlyMarked || l.contains(shellMarker))) {
        if (line != null && !done) out.add(line);
        done = done || line != null;
        continue;
      }
      out.add(l);
    }
    if (inSection) sectionEnd = out.length;
    if (line != null && !done) {
      if (seen) {
        // after the section's last non-empty line
        var at = sectionEnd;
        while (at > 0 && out[at - 1].trim().isEmpty) {
          at--;
        }
        out.insert(at, line);
      } else {
        if (out.isNotEmpty && out.last.trim().isNotEmpty) out.add('');
        out
          ..add('[$section]')
          ..add(line);
      }
    }
    return out.isEmpty ? '' : '${out.join('\n')}\n';
  }

  /// The shell text colour we set ([bar] text with our marker), or null.
  static String? shellTextColor(String text) {
    var section = '';
    for (final l in const LineSplitter().convert(text)) {
      final h = RegExp(r'^\s*\[([A-Za-z0-9_.-]+)\]').firstMatch(l);
      if (h != null) {
        section = h.group(1)!;
        continue;
      }
      if (section != 'bar' || !l.contains(shellMarker)) continue;
      final m = RegExp(r'''^\s*text\s*=\s*["'](#[0-9a-fA-F]{6})["']''').firstMatch(l);
      if (m != null) return m.group(1)!.toLowerCase();
    }
    return null;
  }

  /// The Omarchy shell's base text size from its machine-level override ([font] base-size, px).
  static int? omarchyBaseSize(String text) {
    var section = '';
    for (final l in const LineSplitter().convert(text)) {
      final h = RegExp(r'^\s*\[([A-Za-z0-9_.-]+)\]').firstMatch(l);
      if (h != null) {
        section = h.group(1)!;
        continue;
      }
      final m = section == 'font' ? RegExp(r'^\s*base-size\s*=\s*([0-9]+)').firstMatch(l) : null;
      if (m != null) return int.tryParse(m.group(1)!);
    }
    return null;
  }

  /// Writes the shell's override in place (not by rename): the shell watches this file, and
  /// Omarchy's own `omarchy display text size` writes it the same way.
  /// The file is opened first (never through a symlink, never blocking on a FIFO, created when
  /// missing) and checked to be a regular file of this user on the opened descriptor; then that file
  /// is truncated and written.
  void _writeShellToml(String text) {
    final path = omarchyShellToml;
    final t = FileSystemEntity.typeSync(path, followLinks: false);
    if (t != FileSystemEntityType.notFound && t != FileSystemEntityType.file) throw RouteError('refused', trf('Not a regular file or too large: {0}', [path]));
    try {
      Directory(p.dirname(path)).createSync(recursive: true);
      final raf = Posix.instance.openOwnRegular(path, mode: FileMode.write);
      if (raf == null) throw RouteError('refused', trf('Not a regular file or too large: {0}', [path]));
      try {
        raf.writeStringSync(text);
        raf.flushSync();
      } finally {
        raf.closeSync();
      }
    } on FileSystemException catch (e) {
      throw RouteError('failed', e.message);
    }
  }

  /// shell.toml's text for a change: '' when there is none; a file that is there but can't be read
  /// whole (a symlink, a FIFO, too large, not UTF-8) is refused, never replaced by our lines alone.
  String _readShellTomlForChange() {
    final path = omarchyShellToml;
    if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) return '';
    final text = readTextCapped(File(path), maxBytes: _maxConfigBytes, followLinks: false);
    if (text == null) throw RouteError('refused', trf('Not a regular file or too large: {0}', [path]));
    return text;
  }

  // ---------------------------------------------------------------- appearance.get

  Future<Map<String, dynamic>> get() async {
    final gtkUi = _hasGsettings ? await _gget('font-name') : null;
    final gtk = gtkUi != null;
    final fams = await families();
    final kdeText = _kde ? _read(kdeglobals) : '';
    // fonts
    Map<String, dynamic>? interfaceFont, documentFont, monoFont;
    if (gtk) {
      final (f, s) = splitPango(gtkUi);
      interfaceFont = {'family': f, 'size': s};
      final doc = await _gget('document-font-name');
      if (doc != null) {
        final (df, ds) = splitPango(doc);
        documentFont = {'family': df, 'size': ds};
      }
    } else if (_kde) {
      final (f, s) = splitQfont(kdeIniValue(kdeText, 'General', 'font') ?? _kdeFont);
      interfaceFont = {'family': f, 'size': s};
    } else if (_cosmic) {
      interfaceFont = {'family': _cosmicFamily('interface_font'), 'size': null};
    }
    if (omarchy) {
      final r = await _run(['omarchy', 'font', 'current'], timeout: const Duration(seconds: 5));
      monoFont = {'family': r.ok && r.stdout.trim().isNotEmpty ? r.stdout.trim().split('\n').first : null, 'size': null};
    } else if (gtk) {
      final mono = await _gget('monospace-font-name');
      if (mono != null) {
        final (f, s) = splitPango(mono);
        monoFont = {'family': f, 'size': s};
      }
    } else if (_kde) {
      final (f, s) = splitQfont(kdeIniValue(kdeText, 'General', 'fixed') ?? _kdeFixed);
      monoFont = {'family': f, 'size': s};
    } else if (_cosmic) {
      monoFont = {'family': _cosmicFamily('monospace_font'), 'size': null};
    }

    // text size
    double? scale;
    if (gtk) scale = finite(await _gget('text-scaling-factor'));
    final terms = [
      for (final t in installedTerminals())
        {'id': t.id, 'name': t.name, 'size': terminalSize(t.id, _read(_terminalFile(t))), 'file': _terminalFile(t)},
    ];

    // rendering
    var renderingOwnedByOther = false;
    try {
      _ownRendering();
    } on RouteError {
      renderingOwnedByOther = true;
    }
    final rendering = await _rendering(gtk: gtk);

    String? cjk;
    if (omarchy) {
      final r = await _run(['omarchy', 'font', 'cjk'], timeout: const Duration(seconds: 5));
      final v = r.stdout.trim();
      cjk = r.ok && cjkForms.contains(v) ? v : 'default';
    }

    final cursorOk = _kde || _hyprland || gtk;
    final cursor = cursorOk ? await _cursor(gtk: gtk) : null;
    final shellText = omarchy ? _read(omarchyShellToml) : '';

    return {
      'desktop': ctx.desktop.name,
      'omarchy': omarchy,
      'gtk': gtk,
      'fonts': {
        'interface': interfaceFont,
        'document': documentFont,
        'monospace': monoFont,
        // where the size is set with the font (COSMIC has none; Omarchy's terminals carry it)
        'sizes': gtk || _kde,
        'monoSize': (gtk && !omarchy) || _kde,
        'families': fams.all,
        'monoFamilies': fams.mono,
        'nerdFonts': omarchy
            ? [for (final n in nerdFonts) {'id': n.id, 'label': n.label, 'family': n.family, 'installed': fams.all.contains(n.family) || fams.mono.contains(n.family)}]
            : const [],
      },
      'text': {
        'scale': scale,
        'scales': textScales,
        'omarchySize': omarchy ? (omarchyBaseSize(shellText) ?? 12) : null,
        'terminals': terms,
      },
      'rendering': {
        ...rendering,
        'managed': !renderingOwnedByOther && FileSystemEntity.typeSync(renderingFile, followLinks: false) == FileSystemEntityType.file,
        'blocked': renderingOwnedByOther,
        'file': renderingFile,
        'desktop': gtk ? 'gtk' : (_kde ? 'kde' : 'fontconfig'),
      },
      'cjk': cjk,
      'cursor': cursor == null
          ? null
          : {
              'theme': cursor.theme,
              'size': cursor.size,
              'themes': cursorThemes(),
              'sizes': cursorSizes,
              'live': _hyprland || _kde || gtk,
              'saved': !_hyprland || hypr.read()['cursor'] is Map,
            },
      'shellText': omarchy ? {'color': shellTextColor(shellText), 'file': omarchyShellToml} : null,
    };
  }

  // ---------------------------------------------------------------- appearance.set

  /// The keys `appearance.set` takes.
  static final keys = <String>{
    'interface.family', 'interface.size', 'document.family', 'document.size', 'monospace.family', 'monospace.size',
    'text.scale', 'text.omarchy', 'rendering.antialias', 'rendering.hinting', 'rendering.rgba', 'cjk',
    'cursor.theme', 'cursor.size', 'shell.text',
    for (final t in terminals) 'terminal.${t.id}',
  };

  static double _size(Object? v, double min, double max) {
    if (v is! num || !v.isFinite) throw RouteError('bad_params', 'value');
    return (v.toDouble() * 2).round().clamp(min * 2, max * 2) / 2;
  }

  /// `appearance.set` {key, value}: the value before comes back as `previous` (for Undo).
  Future<Map<String, dynamic>> set(Map<String, dynamic> params) async {
    final key = params['key'];
    if (key is! String || !keys.contains(key)) throw RouteError('bad_params', 'key');
    final value = params['value'];
    return _serial(() async {
      final previous = await switch (key) {
        'interface.family' || 'interface.size' || 'document.family' || 'document.size' || 'monospace.family' || 'monospace.size' => _setFont(key, value),
        'text.scale' => _setScale(value),
        'text.omarchy' => _setOmarchyText(value),
        'rendering.antialias' || 'rendering.hinting' || 'rendering.rgba' => _setRendering(key.substring(10), value),
        'cjk' => _setCjk(value),
        'cursor.theme' || 'cursor.size' => _setCursor(key.substring(7), value),
        'shell.text' => _setShellText(value),
        _ => _setTerminalKey(key.substring(9), value),
      };
      return {'ok': true, 'previous': previous};
    });
  }

  Future<Object?> _setFont(String key, Object? value) async {
    final [role, field] = key.split('.');
    final gtk = _hasGsettings && await _gget('font-name') != null;
    String? family;
    double? size;
    if (field == 'family') {
      if (value is! String || value.isEmpty) throw RouteError('bad_params', 'value');
      final fams = await families();
      final list = role == 'monospace' ? fams.mono : fams.all;
      if (list.isEmpty) throw RouteError('unavailable', tr('The installed fonts could not be listed (fc-list)'));
      if (!list.contains(value)) throw RouteError('bad_params', trf('{0} is not an installed font', [value]));
      family = value;
    } else {
      size = _size(value, minFontSize, maxFontSize);
    }
    forgetDesktopFonts(ctx);
    // Omarchy: the monospace font is Omarchy's (terminals, bar, lock screen, fontconfig).
    if (role == 'monospace' && omarchy) {
      if (family == null) throw RouteError('unavailable', tr('On Omarchy the terminal font size is set under Text size'));
      final r = await _run(['omarchy', 'font', 'current'], timeout: const Duration(seconds: 5));
      await _must(['omarchy', 'font', 'set', family], timeout: const Duration(seconds: 60));
      return r.ok ? r.stdout.trim().split('\n').first : null;
    }
    if (gtk) {
      final gkey = switch (role) { 'interface' => 'font-name', 'document' => 'document-font-name', _ => 'monospace-font-name' };
      final old = await _gget(gkey) ?? '';
      final (oldFamily, oldSize) = splitPango(old);
      final next = pango(family ?? oldFamily, size ?? oldSize ?? 11);
      await _gset(gkey, gvString(next));
      if (role == 'interface') _syncGtkIni(next);
      if (role == 'monospace' && family != null && ctx.desktop == DesktopId.hyprland) await _syncFoot(family);
      return field == 'family' ? oldFamily : oldSize;
    }
    if (_kde) {
      if (role == 'document') throw RouteError('unavailable', tr('KDE Plasma has no separate document font'));
      final text = _read(kdeglobals);
      final k = role == 'interface' ? 'font' : 'fixed';
      final old = kdeIniValue(text, 'General', k);
      final (oldFamily, oldSize) = splitQfont(old ?? (role == 'interface' ? _kdeFont : _kdeFixed));
      await _kwrite('kdeglobals', 'General', k, qfontWith(old, family: family, size: size, fallback: role == 'interface' ? _kdeFont : _kdeFixed));
      if (role == 'interface' && family != null) {
        for (final (g, fk) in _kdeFollowers) {
          final v = kdeIniValue(text, g, fk);
          if (v != null && splitQfont(v).$1 == oldFamily) await _kwrite('kdeglobals', g, fk, qfontWith(v, family: family, fallback: _kdeFont));
        }
      }
      await _kdeNotify(1);
      return field == 'family' ? oldFamily : oldSize;
    }
    if (_cosmic && field == 'family' && role != 'document') {
      final k = role == 'interface' ? 'interface_font' : 'monospace_font';
      final old = _cosmicFamily(k);
      _setCosmicFamily(k, family!);
      return old;
    }
    throw RouteError('unavailable', tr('This desktop has no setting for that'));
  }

  /// GTK's settings.ini `gtk-font-name=` lines that are there follow the interface font.
  void _syncGtkIni(String font) {
    // One line of INI only (gsettings' value is untrusted: no line break may add keys or sections).
    if (font.contains(_control)) return;
    for (final v in ['gtk-3.0', 'gtk-4.0']) {
      final path = p.join(ctx.paths.config, v, 'settings.ini');
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file) continue;
      final text = readTextCapped(File(path), maxBytes: 64 * 1024);
      if (text == null || !RegExp(r'^\s*gtk-font-name\s*=', multiLine: true).hasMatch(text)) continue;
      atomicWrite(path, text.replaceAll(RegExp(r'^\s*gtk-font-name\s*=.*$', multiLine: true), 'gtk-font-name=$font'));
    }
  }

  /// foot.ini's primary font family follows the monospace font (as in Maprisma Theme).
  Future<void> _syncFoot(String family) async {
    // A family fontconfig would read as more than a name (":size=", ",fallback", "=") is left out.
    if (!saneFamily(family) || family.contains(RegExp(r'[:,=\\]'))) return;
    final path = p.join(ctx.paths.config, 'foot', 'foot.ini');
    if (!FileSystemEntity.isFileSync(path)) return;
    await _replaceConfig(path, (text) {
      final lines = const LineSplitter().convert(text);
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].trimLeft().startsWith('[')) break;
        final m = RegExp(r'^(\s*font\s*=\s*)([^:,]*)(.*)$').firstMatch(lines[i]);
        if (m == null) continue;
        lines[i] = '${m.group(1)}$family${m.group(3)}';
        return '${lines.join('\n')}\n';
      }
      return text;
    });
  }

  Future<Object?> _setScale(Object? value) async {
    if (!_hasGsettings) throw RouteError('unavailable', tr('This desktop has no setting for that'));
    final v = value is num && value.isFinite ? double.parse(value.toDouble().clamp(minScale, maxScale).toStringAsFixed(2)) : throw RouteError('bad_params', 'value');
    final old = finite(await _gget('text-scaling-factor'));
    await _gset('text-scaling-factor', '$v');
    return old;
  }

  Future<Object?> _setOmarchyText(Object? value) async {
    if (!omarchy) throw RouteError('unavailable', tr('Only on Omarchy'));
    if (value is! num || !value.isFinite) throw RouteError('bad_params', 'value');
    final v = value.round().clamp(minOmarchyText, maxOmarchyText);
    final old = omarchyBaseSize(_read(omarchyShellToml)) ?? 12;
    await _must(['omarchy', 'display', 'text', 'size', '$v'], timeout: const Duration(seconds: 30));
    return old;
  }

  Future<Object?> _setTerminalKey(String id, Object? value) async {
    final t = installedTerminals().where((t) => t.id == id).firstOrNull;
    if (t == null) throw RouteError('unavailable', trf('{0} is not installed or has no config file', [id]));
    final size = _size(value, minFontSize, maxFontSize);
    final old = terminalSize(t.id, _read(_terminalFile(t)));
    await _setTerminal(t, size);
    return old;
  }

  Future<Object?> _setRendering(String field, Object? value) async {
    final allowed = switch (field) { 'antialias' => antialiasModes, 'hinting' => hintingModes, _ => rgbaOrders };
    if (value is! String || !allowed.contains(value)) throw RouteError('bad_params', 'value');
    final gtk = _hasGsettings && await _gget('font-name') != null;
    _ownRendering(); // refuses someone else's file before anything is written
    final now = await _rendering(gtk: gtk);
    final previous = now[field];
    final next = {...now, field: value};
    await _applyRendering(next, gtk: gtk);
    return previous;
  }

  Future<void> _applyRendering(Map<String, String> v, {required bool gtk}) async {
    final a = v['antialias']!, h = v['hinting']!, r = v['rgba']!;
    atomicWrite(renderingFile, renderingConf(a, h, r));
    if (gtk) {
      await _gset('font-antialiasing', gvString(a == 'subpixel' ? 'rgba' : a));
      await _gset('font-hinting', gvString(h));
      await _gset('font-rgba-order', gvString(r));
    } else if (_kde) {
      await _kwrite('kdeglobals', 'General', 'XftAntialias', a == 'none' ? 'false' : 'true');
      await _kwrite('kdeglobals', 'General', 'XftHintStyle', 'hint$h');
      await _kwrite('kdeglobals', 'General', 'XftSubPixel', a == 'subpixel' ? r : 'none');
      await _kdeNotify(0);
    }
  }

  Future<Object?> _setCjk(Object? value) async {
    if (!omarchy) throw RouteError('unavailable', tr('Only on Omarchy'));
    if (value is! String || !cjkForms.contains(value)) throw RouteError('bad_params', 'value');
    final r = await _run(['omarchy', 'font', 'cjk'], timeout: const Duration(seconds: 5));
    await _must(['omarchy', 'font', 'cjk', value], timeout: const Duration(seconds: 60));
    return cjkForms.contains(r.stdout.trim()) ? r.stdout.trim() : 'default';
  }

  Future<Object?> _setCursor(String field, Object? value) async {
    final gtk = _hasGsettings && await _gget('font-name') != null;
    if (!_kde && !_hyprland && !gtk) throw RouteError('unavailable', tr('This desktop has no setting for that'));
    final now = await _cursor(gtk: gtk);
    var theme = now.theme, size = now.size;
    if (field == 'theme') {
      if (value is! String || !cursorThemes().contains(value)) throw RouteError('bad_params', trf('{0} is not an installed cursor theme', ['$value']));
      theme = value;
    } else {
      if (value is! num || !value.isFinite) throw RouteError('bad_params', 'value');
      size = value.round().clamp(minCursor, maxCursor);
    }
    await _applyCursor(theme, size, gtk: gtk, field: field);
    return field == 'theme' ? now.theme : now.size;
  }

  Future<void> _applyCursor(String? theme, int? size, {required bool gtk, String? field}) async {
    if (_kde) {
      if (theme == null) {
        await _kwrite('kcminputrc', 'Mouse', 'cursorTheme', null);
        await _kwrite('kcminputrc', 'Mouse', 'cursorSize', null);
      } else {
        if (field != 'size') await _kwrite('kcminputrc', 'Mouse', 'cursorTheme', theme);
        if (field != 'theme') await _kwrite('kcminputrc', 'Mouse', 'cursorSize', '$size');
      }
      final applied = theme ?? 'breeze_cursors';
      if (ctx.runner.which('plasma-apply-cursortheme') != null && _cursorName.hasMatch(applied)) await _run(['plasma-apply-cursortheme', applied]);
      return;
    }
    if (gtk) {
      if (theme == null) {
        await _greset('cursor-theme');
        await _greset('cursor-size');
      } else {
        await _gset('cursor-theme', gvString(theme));
        await _gset('cursor-size', '$size');
      }
    }
    if (_hyprland) {
      String? saveError;
      try {
        await hypr.locked(() async {
          final state = hypr.read();
          if (theme == null) {
            if (!state.containsKey('cursor')) return;
            state.remove('cursor');
          } else {
            state['cursor'] = {'theme': theme, 'size': size, 'hyprcursor': _hyprcursorTheme(theme)};
          }
          await hypr.write(state);
        });
      } on RouteError catch (e) {
        saveError = e.message ?? e.code;
      }
      final live = theme == null ? await _cursor(gtk: gtk) : (theme: theme, size: size!);
      if (!_cursorName.hasMatch(live.theme)) throw RouteError('bad_params', trf('{0} is not an installed cursor theme', [live.theme]));
      await _must(['hyprctl', 'setcursor', live.theme, '${live.size}']);
      if (saveError != null) throw RouteError('failed', trf('The cursor changed but could not be saved: {0}', [saveError]));
    }
  }

  Future<Object?> _setShellText(Object? value) async {
    if (!omarchy) throw RouteError('unavailable', tr('Only on Omarchy'));
    if (value is! String || !_hex.hasMatch(value)) throw RouteError('bad_params', tr('A colour as #rrggbb'));
    final text = _readShellTomlForChange();
    final old = shellTextColor(text);
    var next = text;
    for (final s in shellTextSections) {
      next = tomlSet(next, s, 'text', 'text = "${value.toLowerCase()}" $shellMarker');
    }
    _writeShellToml(next);
    return old;
  }

  // ---------------------------------------------------------------- appearance.reset

  static const groups = {'fonts', 'text', 'rendering', 'cjk', 'cursor', 'shellText'};

  /// `appearance.reset` {group}: the group back to the desktop's defaults.
  Future<Map<String, dynamic>> reset(Map<String, dynamic> params) async {
    final group = params['group'];
    if (group is! String || !groups.contains(group)) throw RouteError('bad_params', 'group');
    return _serial(() async {
      final gtk = _hasGsettings && await _gget('font-name') != null;
      final notes = <String>[];
      switch (group) {
        case 'fonts':
          forgetDesktopFonts(ctx);
          if (gtk) {
            await _greset('font-name');
            await _greset('document-font-name');
            final ui = await _gget('font-name');
            if (ui != null) _syncGtkIni(ui);
            if (!omarchy) await _greset('monospace-font-name');
          }
          if (omarchy) {
            final fams = await families();
            if (fams.mono.contains(omarchyMono)) {
              await _must(['omarchy', 'font', 'set', omarchyMono], timeout: const Duration(seconds: 60));
            } else {
              notes.add(trf('{0} is not installed', [omarchyMono]));
            }
          }
          if (_kde) {
            await _kwrite('kdeglobals', 'General', 'font', null);
            await _kwrite('kdeglobals', 'General', 'fixed', null);
            await _kdeNotify(1);
          }
          if (_cosmic) {
            for (final k in ['interface_font', 'monospace_font']) {
              final f = File(p.join(cosmicTk, k));
              if (f.existsSync()) f.deleteSync();
            }
          }
        case 'text':
          if (omarchy) {
            // shell base size, GTK's factor and the terminals (9 pt) together, Omarchy's way
            await _must(['omarchy', 'display', 'text', 'size', 'reset'], timeout: const Duration(seconds: 30));
          } else {
            if (gtk) await _greset('text-scaling-factor');
            for (final t in installedTerminals()) {
              await _setTerminal(t, _omarchyTerminalDefault(t));
            }
          }
        case 'rendering':
          if (_ownRendering() != null) File(renderingFile).deleteSync();
          if (gtk) {
            for (final k in ['font-antialiasing', 'font-hinting', 'font-rgba-order']) {
              await _greset(k);
            }
          } else if (_kde) {
            for (final k in ['XftAntialias', 'XftHintStyle', 'XftSubPixel']) {
              await _kwrite('kdeglobals', 'General', k, null);
            }
            await _kdeNotify(0);
          }
        case 'cjk':
          if (!omarchy) throw RouteError('unavailable', tr('Only on Omarchy'));
          await _must(['omarchy', 'font', 'cjk', 'default'], timeout: const Duration(seconds: 60));
        case 'cursor':
          if (!_kde && !_hyprland && !gtk) throw RouteError('unavailable', tr('This desktop has no setting for that'));
          await _applyCursor(null, null, gtk: gtk);
        case 'shellText':
          if (!omarchy) throw RouteError('unavailable', tr('Only on Omarchy'));
          final text = _readShellTomlForChange();
          var next = text;
          for (final s in shellTextSections) {
            next = tomlSet(next, s, 'text', null, onlyMarked: true);
          }
          if (next != text) _writeShellToml(next);
      }
      return {'ok': true, 'notes': notes};
    });
  }

  // ---------------------------------------------------------------- appearance.install_font

  /// `appearance.install_font` {id}: one of Omarchy's Nerd Fonts, installed in a visible terminal
  /// (`omarchy install font <name> <package> <family>` opens it and switches to the font after).
  Future<Map<String, dynamic>> installFont(Map<String, dynamic> params) async {
    if (!omarchy) throw RouteError('unavailable', tr('Only on Omarchy'));
    final font = nerdFonts.where((n) => n.id == params['id']).firstOrNull;
    if (font == null) throw RouteError('bad_params', 'id');
    final exe = ctx.runner.which('omarchy')!;
    if (!await startDetached(exe, ['install', 'font', font.name, font.package, font.family])) {
      throw RouteError('failed', trf('could not start {0}', ['omarchy install font']));
    }
    _forgetFamilies();
    return {'started': true, 'family': font.family};
  }
}
