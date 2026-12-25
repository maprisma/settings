import 'dart:io';

import 'package:path/path.dart' as p;

import 'bar_cosmic.dart' show atomicWrite;
import 'catalog_model.dart' show DesktopId;
import 'context.dart';
import 'dir_list.dart' show readTextCapped;
import 'hypr_config.dart';
import 'translations.dart';

/// One input option the page offers: its type and range.
typedef InputOption = ({String type, num? min, num? max, List<String>? choices});

/// The Input devices page across Hyprland, KDE Plasma, and COSMIC: keyboard layouts, special
/// keys, typing repeat, num lock; mouse speed, acceleration, scrolling, primary button;
/// touchpad tap, drag, click and scrolling.
final class InputService {
  InputService(this.ctx) : hypr = HyprConfig(ctx);
  final Ctx ctx;
  final HyprConfig hypr;

  static const options = <String, InputOption>{
    'kb_layout': (type: 'layouts', min: null, max: null, choices: null),
    'kb_options': (type: 'kbOptions', min: null, max: null, choices: null),
    'repeat_delay': (type: 'int', min: 100, max: 2000, choices: null),
    'repeat_rate': (type: 'int', min: 1, max: 100, choices: null),
    'numlock_by_default': (type: 'bool', min: null, max: null, choices: null),
    'sensitivity': (type: 'float', min: -1, max: 1, choices: null),
    'accel_profile': (type: 'choice', min: null, max: null, choices: ['', 'adaptive', 'flat']),
    'natural_scroll': (type: 'bool', min: null, max: null, choices: null),
    'left_handed': (type: 'bool', min: null, max: null, choices: null),
    'scroll_factor': (type: 'float', min: 0.1, max: 5, choices: null),
    'touchpad.disable_while_typing': (type: 'bool', min: null, max: null, choices: null),
    'touchpad.clickfinger_behavior': (type: 'bool', min: null, max: null, choices: null),
    'touchpad.tap_to_click': (type: 'bool', min: null, max: null, choices: null),
    'touchpad.tap_and_drag': (type: 'bool', min: null, max: null, choices: null),
    'touchpad.drag_lock': (type: 'bool', min: null, max: null, choices: null),
    'touchpad.natural_scroll': (type: 'bool', min: null, max: null, choices: null),
    'touchpad.scroll_factor': (type: 'float', min: 0.1, max: 5, choices: null),
  };

  /// kb_options groups the page sets (one choice each); other options are kept.
  static const capsChoices = ['', 'caps:escape', 'caps:ctrl_modifier', 'caps:none', 'caps:backspace'];
  static const composeChoices = ['', 'compose:ralt', 'compose:menu', 'compose:rctrl', 'compose:caps'];

  List<String>? _layouts;

  /// The keyboard layouts (`localectl list-x11-keymap-layouts`).
  Future<List<String>> layouts() async {
    if (_layouts != null) return _layouts!;
    final r = await ctx.runner.run(['localectl', 'list-x11-keymap-layouts'], timeout: const Duration(seconds: 10));
    return _layouts = r.ok ? [for (final l in r.stdout.split('\n')) if (RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(l.trim())) l.trim()] : const [];
  }

  bool _hasTouchpadInProc() {
    final text = readTextCapped(File('/proc/bus/input/devices'), maxBytes: 128 * 1024, followLinks: true);
    if (text == null) return false;
    return RegExp(r'touchpad|trackpad|synaptics|elan|alps', caseSensitive: false).hasMatch(text);
  }

  Future<Map<String, dynamic>> get() async {
    switch (ctx.desktop) {
      case DesktopId.hyprland:
        return _getHypr();
      case DesktopId.kde:
        return _getKde();
      case DesktopId.cosmic:
        return _getCosmic();
      case DesktopId.other:
        return {
          'backend': 'other',
          'unsupported': true,
          'values': const <String, Object?>{},
          'touchpad': false,
          'layouts': await layouts(),
          'capsChoices': capsChoices,
          'composeChoices': composeChoices,
        };
    }
  }

  Future<Map<String, dynamic>> _getHypr() async {
    hypr.need();
    final keys = options.keys.toList();
    final read = await Future.wait([for (final k in keys) hypr.option('input.$k')]);
    final values = <String, Object?>{for (var i = 0; i < keys.length; i++) keys[i]: read[i]};
    final devices = await hypr.json(['devices']) as Map;
    final mice = [for (final m in (devices['mice'] as List? ?? const [])) '${(m as Map)['name']}'];
    return {
      'backend': 'hyprland',
      'values': values,
      'stored': hypr.read()['input'],
      'touchpad': mice.any((n) => RegExp(r'touchpad|trackpad|synaptics|elan|alps', caseSensitive: false).hasMatch(n)),
      'layouts': await layouts(),
      'capsChoices': capsChoices,
      'composeChoices': composeChoices,
    };
  }

  /// Parses an INI file into `{group: {key: value}}`.
  Map<String, Map<String, String>> _readIni(String path) {
    final text = readTextCapped(File(path), maxBytes: 128 * 1024, followLinks: true);
    if (text == null) return const {};
    final out = <String, Map<String, String>>{};
    var group = '';
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) continue;
      if (line.startsWith('[') && line.endsWith(']')) {
        group = line.substring(1, line.length - 1);
        continue;
      }
      final eq = line.indexOf('=');
      if (eq > 0) {
        (out[group] ??= {})[line.substring(0, eq).trim()] = line.substring(eq + 1).trim();
      }
    }
    return out;
  }

  /// Parses `[Libinput][vendor][product][device]` group segments from `kcminputrc`.
  static List<String>? _libinputGroupPath(String groupName) {
    if (!groupName.startsWith('Libinput][')) return null;
    final parts = groupName.split('][');
    return parts.length >= 2 ? parts : null;
  }

  static bool _isTouchpadGroup(String groupName, Map<String, String> values) =>
      RegExp(r'touchpad|trackpad|synaptics|elan|alps', caseSensitive: false).hasMatch(groupName) ||
      values.containsKey('TapToClick') ||
      values.containsKey('DisableWhileTyping');

  Future<Map<String, dynamic>> _getKde() async {
    final kxkb = _readIni(p.join(ctx.paths.config, 'kxkbrc'));
    final kcm = _readIni(p.join(ctx.paths.config, 'kcminputrc'));
    final layout = kxkb['Layout'] ?? const {};
    final kb = kcm['Keyboard'] ?? const {};

    Map<String, String> mouse = kcm['Mouse'] ?? const {};
    Map<String, String> pad = kcm['Touchpad'] ?? kcm['Libinput'] ?? const {};
    var hasLibinputPad = false;
    for (final entry in kcm.entries) {
      if (_libinputGroupPath(entry.key) == null) continue;
      if (_isTouchpadGroup(entry.key, entry.value)) {
        hasLibinputPad = true;
        pad = {...pad, ...entry.value};
      } else {
        mouse = {...mouse, ...entry.value};
      }
    }

    bool boolOf(Map<String, String> m, String k, bool fallback) => switch (m[k]?.toLowerCase()) {
      'true' || '1' => true,
      'false' || '0' => false,
      _ => fallback,
    };
    int intOf(Map<String, String> m, String k, int fallback) => int.tryParse(m[k] ?? '') ?? fallback;
    double doubleOf(Map<String, String> m, String k, double fallback) => double.tryParse(m[k] ?? '') ?? fallback;

    final values = <String, Object?>{
      'kb_layout': layout['LayoutList'] ?? 'us',
      'kb_options': layout['Options'] ?? '',
      'repeat_delay': intOf(kb, 'RepeatDelay', 600),
      'repeat_rate': intOf(kb, 'RepeatRate', 25),
      'numlock_by_default': kb['NumLock'] == '0',
      'sensitivity': doubleOf(mouse, 'PointerAcceleration', doubleOf(mouse, 'XLbInptPointerAcceleration', 0.0)),
      'accel_profile': boolOf(mouse, 'PointerAccelerationProfileFlat', boolOf(mouse, 'XLbInptAccelProfileFlat', false)) ? 'flat' : 'adaptive',
      'natural_scroll': boolOf(mouse, 'NaturalScroll', boolOf(mouse, 'XLbInptNaturalScroll', false)),
      'left_handed': boolOf(mouse, 'LeftHanded', boolOf(mouse, 'XLbInptLeftHanded', false)),
      'scroll_factor': doubleOf(mouse, 'ScrollFactor', 1.0),
      'touchpad.disable_while_typing': boolOf(pad, 'DisableWhileTyping', true),
      'touchpad.clickfinger_behavior': (pad['ClickMethod'] ?? '').toLowerCase() == 'clickfinger' || pad['ClickMethodAreas'] == 'false',
      'touchpad.tap_to_click': boolOf(pad, 'TapToClick', true),
      'touchpad.tap_and_drag': boolOf(pad, 'TapAndDrag', true),
      'touchpad.drag_lock': boolOf(pad, 'TapDragLock', false),
      'touchpad.natural_scroll': boolOf(pad, 'NaturalScroll', false),
      'touchpad.scroll_factor': doubleOf(pad, 'ScrollFactor', 1.0),
    };
    return {
      'backend': 'kde',
      'values': values,
      'touchpad': hasLibinputPad || kcm.containsKey('Touchpad') || _hasTouchpadInProc(),
      'layouts': await layouts(),
      'capsChoices': capsChoices,
      'composeChoices': composeChoices,
    };
  }

  String _cosmicCompDir() => p.join(ctx.paths.config, 'cosmic', 'com.system76.CosmicComp', 'v1');

  String? _ronString(String text, String key) {
    final m = RegExp('\\b$key\\s*:\\s*"([^"]*)"').firstMatch(text);
    return m?[1];
  }

  String? _ronSomeString(String text, String key) {
    final m = RegExp('\\b$key\\s*:\\s*Some\\("([^"]*)"\\)').firstMatch(text);
    return m?[1];
  }

  num? _ronNum(String text, String key) {
    final m = RegExp('\\b$key\\s*:\\s*(?:Some\\()?(-?[0-9]+(?:\\.[0-9]+)?)').firstMatch(text);
    return m == null ? null : num.tryParse(m[1]!);
  }

  bool? _ronBool(String text, String key) {
    final m = RegExp('\\b$key\\s*:\\s*(?:Some\\()?(true|false)').firstMatch(text);
    return m == null ? null : m[1] == 'true';
  }

  Future<Map<String, dynamic>> _getCosmic() async {
    final dir = _cosmicCompDir();
    final xkbText = readTextCapped(File(p.join(dir, 'xkb_config')), maxBytes: 64 * 1024, followLinks: true) ?? '';
    final mouseText = readTextCapped(File(p.join(dir, 'input_default')), maxBytes: 64 * 1024, followLinks: true) ?? '';
    final padFile = File(p.join(dir, 'input_touchpad'));
    final padText = readTextCapped(padFile, maxBytes: 64 * 1024, followLinks: true) ?? '';

    final accelFlat = RegExp(r'\bprofile\s*:\s*Some\(\s*Flat\s*\)').hasMatch(mouseText);
    final clickfinger = RegExp(r'\bclick_method\s*:\s*Some\(\s*Clickfinger\s*\)').hasMatch(padText);

    final values = <String, Object?>{
      'kb_layout': _ronString(xkbText, 'layout') ?? 'us',
      'kb_options': _ronSomeString(xkbText, 'options') ?? '',
      'repeat_delay': (_ronNum(xkbText, 'repeat_delay') ?? 600).round(),
      'repeat_rate': (_ronNum(xkbText, 'repeat_rate') ?? 25).round(),
      'numlock_by_default': _ronBool(xkbText, 'numlock') ?? false,
      'sensitivity': (_ronNum(mouseText, 'speed') ?? 0.0).toDouble(),
      'accel_profile': accelFlat ? 'flat' : 'adaptive',
      'natural_scroll': _ronBool(mouseText, 'natural_scroll') ?? false,
      'left_handed': _ronBool(mouseText, 'left_handed') ?? false,
      'scroll_factor': (_ronNum(mouseText, 'scroll_factor') ?? 1.0).toDouble(),
      'touchpad.disable_while_typing': _ronBool(padText, 'disable_while_typing') ?? true,
      'touchpad.clickfinger_behavior': clickfinger,
      'touchpad.tap_to_click': _ronBool(padText, 'enabled') ?? true,
      'touchpad.tap_and_drag': _ronBool(padText, 'drag') ?? true,
      'touchpad.drag_lock': _ronBool(padText, 'drag_lock') ?? false,
      'touchpad.natural_scroll': _ronBool(padText, 'natural_scroll') ?? false,
      'touchpad.scroll_factor': (_ronNum(padText, 'scroll_factor') ?? 1.0).toDouble(),
    };

    return {
      'backend': 'cosmic',
      'values': values,
      'touchpad': padFile.existsSync() || _hasTouchpadInProc(),
      'layouts': await layouts(),
      'capsChoices': capsChoices,
      'composeChoices': composeChoices,
    };
  }

  /// `input.set` {key, value}; `value: null` takes the Manager's value out (Hyprland).
  Future<Map<String, dynamic>> set(Map<String, dynamic> params) async {
    final key = params['key'];
    final o = options[key];
    if (key is! String || o == null) throw RouteError('bad_params', 'key');
    final value = params['value'];
    if (value != null) {
      final ok = switch (o.type) {
        'bool' => value is bool,
        'int' => value is int && value >= o.min! && value <= o.max!,
        'float' => value is num && value >= o.min! && value <= o.max!,
        'choice' => value is String && o.choices!.contains(value),
        'layouts' => value is String && value.isNotEmpty && value.split(',').length <= 4 && value.split(',').every((l) => RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(l)),
        'kbOptions' => value is String && value.length <= 200 && (value.isEmpty || value.split(',').every((x) => RegExp(r'^[a-z0-9_]+:[a-z0-9_]+$').hasMatch(x))),
        _ => false,
      };
      if (!ok) throw RouteError('bad_params', 'value');
      if (o.type == 'layouts') {
        final known = await layouts();
        if (known.isNotEmpty && !value.split(',').every(known.contains)) throw RouteError('bad_params', tr('unknown keyboard layout'));
      }
    }

    switch (ctx.desktop) {
      case DesktopId.hyprland:
        return _setHypr(key, o, value);
      case DesktopId.kde:
        return _setKde(key, o, value);
      case DesktopId.cosmic:
        return _setCosmic(key, o, value);
      case DesktopId.other:
        throw RouteError('unavailable', tr('Input device settings are not supported on this desktop'));
    }
  }

  Future<Map<String, dynamic>> _setHypr(String key, InputOption o, Object? value) async {
    hypr.need();
    return hypr.locked(() async {
      final state = hypr.read();
      final input = state['input'] as Map<String, dynamic>;
      if (value == null || (key == 'accel_profile' && value == '')) {
        input.remove(key);
      } else {
        input[key] = o.type == 'float' ? (value as num).toDouble() : value;
      }
      return await hypr.write(state);
    });
  }

  Future<void> _kwriteGroups(String file, List<String> groups, String key, String? value) async {
    final r = await ctx.runner.run(
      [
        'kwriteconfig6',
        '--file',
        file,
        for (final g in groups) ...['--group', g],
        '--key',
        key,
        if (value == null) '--delete' else ...['--', value],
      ],
      timeout: const Duration(seconds: 8),
    );
    if (!r.ok) {
      throw RouteError('command_failed', r.stderr.trim().isEmpty ? 'kwriteconfig6 failed' : r.stderr.trim());
    }
  }

  Future<void> _kwrite(String file, String group, String key, String? value) =>
      _kwriteGroups(file, [group], key, value);

  Future<void> _kwriteLibinput({
    required bool touchpad,
    required String libinputKey,
    required String legacyGroup,
    required String legacyKey,
    required String? value,
  }) async {
    final kcm = _readIni(p.join(ctx.paths.config, 'kcminputrc'));
    final targets = <List<String>>[];
    for (final entry in kcm.entries) {
      final path = _libinputGroupPath(entry.key);
      if (path == null) continue;
      if (_isTouchpadGroup(entry.key, entry.value) == touchpad) {
        targets.add(path);
      }
    }
    if (targets.isEmpty) {
      await _kwrite('kcminputrc', legacyGroup, legacyKey, value);
      return;
    }
    for (final path in targets) {
      await _kwriteGroups('kcminputrc', path, libinputKey, value);
    }
  }

  Future<Map<String, dynamic>> _setKde(String key, InputOption o, Object? value) async {
    if (ctx.runner.which('kwriteconfig6') == null) {
      throw RouteError('unavailable', tr('kwriteconfig6 not found'));
    }
    final v = value == null ? null : (o.type == 'float' ? (value as num).toDouble() : value);
    switch (key) {
      case 'kb_layout':
        await _kwrite('kxkbrc', 'Layout', 'LayoutList', v as String?);
        await _kwrite('kxkbrc', 'Layout', 'Use', v == null ? null : 'true');
      case 'kb_options':
        final opts = v as String?;
        await _kwrite('kxkbrc', 'Layout', 'Options', opts == null || opts.isEmpty ? null : opts);
        await _kwrite('kxkbrc', 'Layout', 'ResetOldOptions', opts == null || opts.isEmpty ? null : 'true');
      case 'repeat_delay':
        await _kwrite('kcminputrc', 'Keyboard', 'RepeatDelay', v?.toString());
      case 'repeat_rate':
        await _kwrite('kcminputrc', 'Keyboard', 'RepeatRate', v?.toString());
      case 'numlock_by_default':
        await _kwrite('kcminputrc', 'Keyboard', 'NumLock', v == null ? null : (v == true ? '0' : '2'));
      case 'sensitivity':
        await _kwriteLibinput(touchpad: false, libinputKey: 'PointerAcceleration', legacyGroup: 'Mouse', legacyKey: 'XLbInptPointerAcceleration', value: v?.toString());
      case 'accel_profile':
        await _kwriteLibinput(touchpad: false, libinputKey: 'PointerAccelerationProfileFlat', legacyGroup: 'Mouse', legacyKey: 'XLbInptAccelProfileFlat', value: v == null ? null : (v == 'flat' ? 'true' : 'false'));
      case 'natural_scroll':
        await _kwriteLibinput(touchpad: false, libinputKey: 'NaturalScroll', legacyGroup: 'Mouse', legacyKey: 'XLbInptNaturalScroll', value: v?.toString());
      case 'left_handed':
        await _kwriteLibinput(touchpad: false, libinputKey: 'LeftHanded', legacyGroup: 'Mouse', legacyKey: 'XLbInptLeftHanded', value: v?.toString());
      case 'scroll_factor':
        await _kwriteLibinput(touchpad: false, libinputKey: 'ScrollFactor', legacyGroup: 'Mouse', legacyKey: 'ScrollFactor', value: v?.toString());
      case 'touchpad.disable_while_typing':
        await _kwriteLibinput(touchpad: true, libinputKey: 'DisableWhileTyping', legacyGroup: 'Touchpad', legacyKey: 'DisableWhileTyping', value: v?.toString());
      case 'touchpad.clickfinger_behavior':
        await _kwriteLibinput(touchpad: true, libinputKey: 'ClickMethod', legacyGroup: 'Touchpad', legacyKey: 'ClickMethod', value: v == null ? null : (v == true ? 'clickfinger' : 'areas'));
      case 'touchpad.tap_to_click':
        await _kwriteLibinput(touchpad: true, libinputKey: 'TapToClick', legacyGroup: 'Touchpad', legacyKey: 'TapToClick', value: v?.toString());
      case 'touchpad.tap_and_drag':
        await _kwriteLibinput(touchpad: true, libinputKey: 'TapAndDrag', legacyGroup: 'Touchpad', legacyKey: 'TapAndDrag', value: v?.toString());
      case 'touchpad.drag_lock':
        await _kwriteLibinput(touchpad: true, libinputKey: 'TapDragLock', legacyGroup: 'Touchpad', legacyKey: 'TapDragLock', value: v?.toString());
      case 'touchpad.natural_scroll':
        await _kwriteLibinput(touchpad: true, libinputKey: 'NaturalScroll', legacyGroup: 'Touchpad', legacyKey: 'NaturalScroll', value: v?.toString());
      case 'touchpad.scroll_factor':
        await _kwriteLibinput(touchpad: true, libinputKey: 'ScrollFactor', legacyGroup: 'Touchpad', legacyKey: 'ScrollFactor', value: v?.toString());
    }
    if (ctx.runner.which('qdbus6') != null) {
      await ctx.runner.run(['qdbus6', 'org.kde.KWin', '/KWin', 'reconfigure'], timeout: const Duration(seconds: 8));
      if (key == 'kb_layout' || key == 'kb_options') {
        await ctx.runner.run(['qdbus6', 'org.kde.keyboard', '/Layouts', 'reloadConfig'], timeout: const Duration(seconds: 8));
      }
    }
    return {'written': true};
  }

  /// Updates [key] in a RON struct string while preserving all unrelated fields.
  static String _upsertRonField(String existing, String key, String valueExpr, {String indent = '    '}) {
    final base = existing.trim().isEmpty ? '(\n)' : existing;
    final lineRe = RegExp('^([ \\t]*)${RegExp.escape(key)}\\s*:[^,\\n]*(,?)', multiLine: true);
    if (lineRe.hasMatch(base)) {
      return base.replaceFirstMapped(lineRe, (m) => '${m[1]}$key: $valueExpr${m[2]!.isEmpty ? ',' : m[2]}');
    }
    final closeIdx = base.lastIndexOf(')');
    if (closeIdx < 0) return '(\n$indent$key: $valueExpr,\n)\n';
    final before = base.substring(0, closeIdx).trimRight();
    final needsComma = before.isNotEmpty && !before.endsWith('(') && !before.endsWith(',');
    return '$before${needsComma ? ',' : ''}\n$indent$key: $valueExpr,\n)\n';
  }

  /// Updates [innerKey] inside `blockKey: Some((...))` while preserving sibling fields.
  static String _upsertRonNested(String existing, String blockKey, String innerKey, String valueExpr) {
    final base = existing.trim().isEmpty ? '(\n)' : existing;
    final blockRe = RegExp('([ \\t]*)${RegExp.escape(blockKey)}\\s*:\\s*Some\\(\\(([\\s\\S]*?)\\)\\)(,?)');
    final match = blockRe.firstMatch(base);
    if (match != null) {
      final indent = match[1]!;
      final inner = match[2]!;
      final comma = match[3]!.isEmpty ? ',' : match[3]!;
      final innerRe = RegExp('^([ \\t]*)${RegExp.escape(innerKey)}\\s*:[^,\\n]*(,?)', multiLine: true);
      final updatedInner = innerRe.hasMatch(inner)
          ? inner.replaceFirstMapped(innerRe, (m) => '${m[1]}$innerKey: $valueExpr${m[2]!.isEmpty ? ',' : m[2]}')
          : '${inner.trimRight().isEmpty ? '' : '${inner.trimRight()}${inner.trimRight().endsWith(',') ? '' : ','}'}\n$indent    $innerKey: $valueExpr,\n$indent';
      return base.replaceRange(match.start, match.end, '$indent$blockKey: Some((\n${updatedInner.trimLeft().trimRight()}\n$indent))$comma');
    }
    return _upsertRonField(base, blockKey, 'Some((\n        $innerKey: $valueExpr,\n    ))');
  }

  Future<Map<String, dynamic>> _setCosmic(String key, InputOption o, Object? value) async {
    final dir = _cosmicCompDir();
    Directory(dir).createSync(recursive: true);

    if (key.startsWith('kb_') || key.startsWith('repeat_') || key == 'numlock_by_default') {
      final path = p.join(dir, 'xkb_config');
      var text = readTextCapped(File(path), maxBytes: 64 * 1024, followLinks: true) ?? '(\n)';
      switch (key) {
        case 'kb_layout':
          text = _upsertRonField(text, 'layout', '"${value ?? 'us'}"');
        case 'kb_options':
          final opts = '${value ?? ''}';
          text = _upsertRonField(text, 'options', opts.isEmpty ? 'None' : 'Some("$opts")');
        case 'repeat_delay':
          text = _upsertRonField(text, 'repeat_delay', '${(value as num?)?.round() ?? 600}');
        case 'repeat_rate':
          text = _upsertRonField(text, 'repeat_rate', '${(value as num?)?.round() ?? 25}');
        case 'numlock_by_default':
          text = _upsertRonField(text, 'numlock', '${value == true}');
      }
      atomicWrite(path, text);
    } else if (key.startsWith('touchpad.')) {
      final path = p.join(dir, 'input_touchpad');
      var text = readTextCapped(File(path), maxBytes: 64 * 1024, followLinks: true) ?? '(\n)';
      switch (key) {
        case 'touchpad.disable_while_typing':
          text = _upsertRonField(text, 'disable_while_typing', 'Some(${value != false})');
        case 'touchpad.clickfinger_behavior':
          text = _upsertRonField(text, 'click_method', 'Some(${value == true ? 'Clickfinger' : 'ButtonAreas'})');
        case 'touchpad.tap_to_click':
          text = _upsertRonNested(text, 'tap_config', 'enabled', '${value != false}');
        case 'touchpad.tap_and_drag':
          text = _upsertRonNested(text, 'tap_config', 'drag', '${value != false}');
        case 'touchpad.drag_lock':
          text = _upsertRonNested(text, 'tap_config', 'drag_lock', '${value == true}');
        case 'touchpad.natural_scroll':
          text = _upsertRonNested(text, 'scroll_config', 'natural_scroll', 'Some(${value == true})');
        case 'touchpad.scroll_factor':
          text = _upsertRonNested(text, 'scroll_config', 'scroll_factor', 'Some(${(value as num?)?.toDouble() ?? 1.0})');
      }
      atomicWrite(path, text);
    } else {
      final path = p.join(dir, 'input_default');
      var text = readTextCapped(File(path), maxBytes: 64 * 1024, followLinks: true) ?? '(\n)';
      switch (key) {
        case 'sensitivity':
          text = _upsertRonNested(text, 'acceleration', 'speed', '${(value as num?)?.toDouble() ?? 0.0}');
        case 'accel_profile':
          text = _upsertRonNested(text, 'acceleration', 'profile', 'Some(${value == 'flat' ? 'Flat' : 'Adaptive'})');
        case 'left_handed':
          text = _upsertRonField(text, 'left_handed', 'Some(${value == true})');
        case 'natural_scroll':
          text = _upsertRonNested(text, 'scroll_config', 'natural_scroll', 'Some(${value == true})');
        case 'scroll_factor':
          text = _upsertRonNested(text, 'scroll_config', 'scroll_factor', 'Some(${(value as num?)?.toDouble() ?? 1.0})');
      }
      atomicWrite(path, text);
    }
    return {'written': true};
  }
}
