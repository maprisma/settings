import 'dart:async';
import 'dart:convert';

import 'catalog_model.dart' show DesktopId;
import 'context.dart';
import 'hypr_config.dart';
import 'translations.dart';

/// The Displays page on Hyprland (COSMIC Settings' Displays without the arrangement canvas and
/// Night Light): per monitor on/off, resolution with refresh rate, scale, orientation, variable
/// refresh rate, position and mirroring. Read with `hyprctl monitors all`, written to
/// hypr-manager.lua (HyprConfig). Every change goes back by itself after [keepFor] unless it is
/// kept (`displays.keep`, COSMIC's "Keep changes?"): here in the core, so a closed or slow page
/// can't leave a mode the screen can't show. Further changes before that go back to the values
/// before the first one.
final class DisplaysService {
  DisplaysService(this.ctx) : hypr = HyprConfig(ctx);
  final Ctx ctx;
  final HyprConfig hypr;

  /// The monitors' stored values before the changes not kept yet (null: nothing to undo).
  Map<String, dynamic>? _undo;
  List<String>? _kdeUndoArgs;

  /// How long a change waits to be kept.
  Duration keepFor = const Duration(seconds: 15);
  Timer? _revert;

  /// A change was made and is neither kept nor undone yet.
  bool _unkept = false;

  /// Changes, keeps, undos and the timer's undo run one after the other (a write awaits
  /// `hyprctl reload`, and the window may send the next request meanwhile).
  Future<void> _queue = Future<void>.value();
  Future<T> _serial<T>(Future<T> Function() f) {
    final run = _queue.then((_) => f());
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  static const scales = [1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0];
  static const positions = ['auto', 'auto-right', 'auto-left', 'auto-up', 'auto-down', 'auto-center-right', 'auto-center-left'];

  /// "3840x2160@120.00Hz" → "3840x2160@120.00".
  static String modeOf(String m) => m.endsWith('Hz') ? m.substring(0, m.length - 2) : m;

  static int _kdeRotationToTransform(Object? rot) => switch (rot) {
    2 || 90 => 1,
    4 || 180 => 2,
    8 || 270 => 3,
    _ => 0,
  };

  static String _kdeRawRotationArg(Object? rot) => switch (rot) {
    2 || 90 => 'left',
    4 || 180 => 'inverted',
    8 || 270 => 'right',
    16 => 'flipped',
    32 => 'flipped90',
    64 => 'flipped180',
    128 => 'flipped270',
    _ => 'normal',
  };

  static String _transformToKdeRotation(int t) => switch (t) {
    1 => 'left',
    2 => 'inverted',
    3 => 'right',
    _ => 'normal',
  };

  static String _vrrToKde(int v) => switch (v) {
    1 => 'always',
    2 => 'automatic',
    _ => 'never',
  };

  Future<List<Map<String, dynamic>>> _kdeOutputs() async {
    if (ctx.runner.which('kscreen-doctor') == null) {
      throw RouteError('unavailable', tr('kscreen-doctor not found'));
    }
    final r = await ctx.runner.run(['kscreen-doctor', '-j'], timeout: const Duration(seconds: 6));
    if (r.code != 0) {
      throw RouteError('unavailable', r.stderr.trim().isEmpty ? 'kscreen-doctor failed' : r.stderr.trim());
    }
    final decoded = jsonDecode(r.stdout);
    if (decoded is! Map || decoded['outputs'] is! List) {
      throw RouteError('unavailable', 'Invalid kscreen-doctor output');
    }
    return [
      for (final o in decoded['outputs'] as List)
        if (o is Map && o['connected'] == true) Map<String, dynamic>.from(o),
    ];
  }

  static String _kdeModeString(Map mode) {
    final size = mode['size'] as Map? ?? const {};
    final w = size['width'] ?? 0;
    final h = size['height'] ?? 0;
    final rate = (mode['refreshRate'] as num?)?.toDouble() ?? 60.0;
    return '${w}x$h@${rate.toStringAsFixed(2)}';
  }

  Future<Map<String, dynamic>> _getKde() async {
    final outputs = await _kdeOutputs();
    final monitors = <Map<String, dynamic>>[];
    for (final o in outputs) {
      final modes = (o['modes'] as List? ?? const []).whereType<Map>().toList();
      final currentId = '${o['currentModeId'] ?? ''}';
      final currentMode = modes.where((m) => '${m['id']}' == currentId).firstOrNull ?? modes.firstOrNull;
      final modeStr = currentMode != null ? _kdeModeString(currentMode) : '0x0@60.00';
      final pos = o['pos'] as Map? ?? const {};
      final x = pos['x'] ?? 0;
      final y = pos['y'] ?? 0;
      final vrr = (o['vrrPolicy'] as num?)?.toInt() ?? 0;
      final scale = (o['scale'] as num?)?.toDouble() ?? 1.0;
      final seenModes = <String>{};
      final modeStrings = <String>[
        for (final m in modes)
          if (seenModes.add(_kdeModeString(m))) _kdeModeString(m),
      ];
      monitors.add({
        'name': '${o['name']}',
        'description': '${o['name']}',
        'enabled': o['enabled'] == true,
        'mode': modeStr,
        'modes': modeStrings,
        'scale': scale,
        'transform': _kdeRotationToTransform(o['rotation']),
        'vrr': vrr == 1,
        'position': '${x}x$y',
        'mirror': null,
        'stored': {'vrr': vrr, 'position': '${x}x$y'},
      });
    }
    return {
      'monitors': monitors,
      'scales': scales,
      'positions': positions,
      'canUndo': _kdeUndoArgs != null,
      'pending': _unkept,
      'backend': 'kde',
    };
  }

  List<String> _kdeSnapshotArgs(List<Map<String, dynamic>> outputs) {
    final args = <String>[];
    for (final o in outputs) {
      final name = '${o['name']}';
      args.add('output.$name.${o['enabled'] == true ? 'enable' : 'disable'}');
      final currentId = '${o['currentModeId'] ?? ''}';
      if (currentId.isNotEmpty) args.add('output.$name.mode.$currentId');
      final scale = (o['scale'] as num?)?.toDouble() ?? 1.0;
      args.add('output.$name.scale.$scale');
      args.add('output.$name.rotation.${_kdeRawRotationArg(o['rotation'])}');
      final pos = o['pos'] as Map? ?? const {};
      args.add('output.$name.position.${pos['x'] ?? 0},${pos['y'] ?? 0}');
      args.add('output.$name.vrrPolicy.${_vrrToKde((o['vrrPolicy'] as num?)?.toInt() ?? 0)}');
    }
    return args;
  }

  ({int x, int y}) _resolveKdePosition(String pos, String targetName, List<Map<String, dynamic>> outputs) {
    final exact = RegExp(r'^(-?\d{1,5})x(-?\d{1,5})$').firstMatch(pos);
    if (exact != null) {
      return (x: int.parse(exact.group(1)!), y: int.parse(exact.group(2)!));
    }
    final others = [
      for (final o in outputs)
        if ('${o['name']}' != targetName && o['enabled'] == true) o,
    ];
    if (others.isEmpty) return (x: 0, y: 0);
    int minX = 1 << 30, minY = 1 << 30, maxX = -(1 << 30), maxY = -(1 << 30);
    for (final o in others) {
      final p = o['pos'] as Map? ?? const {};
      final s = o['size'] as Map? ?? const {};
      final scale = ((o['scale'] as num?)?.toDouble() ?? 1.0).clamp(0.25, 10.0);
      final x = (p['x'] as num?)?.toInt() ?? 0;
      final y = (p['y'] as num?)?.toInt() ?? 0;
      final w = (((s['width'] as num?)?.toInt() ?? 1920) / scale).round();
      final h = (((s['height'] as num?)?.toInt() ?? 1080) / scale).round();
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (x + w > maxX) maxX = x + w;
      if (y + h > maxY) maxY = y + h;
    }
    if (pos == 'auto') return (x: maxX, y: minY);
    final self = outputs.firstWhere((o) => '${o['name']}' == targetName);
    final selfSize = self['size'] as Map? ?? const {};
    final selfScale = ((self['scale'] as num?)?.toDouble() ?? 1.0).clamp(0.25, 10.0);
    final selfW = (((selfSize['width'] as num?)?.toInt() ?? 1920) / selfScale).round();
    final selfH = (((selfSize['height'] as num?)?.toInt() ?? 1080) / selfScale).round();
    return switch (pos) {
      'auto-right' => (x: maxX, y: minY),
      'auto-left' => (x: minX - selfW, y: minY),
      'auto-up' => (x: minX, y: minY - selfH),
      'auto-down' => (x: minX, y: maxY),
      'auto-center-right' => (x: maxX, y: minY + ((maxY - minY - selfH) ~/ 2)),
      'auto-center-left' => (x: minX - selfW, y: minY + ((maxY - minY - selfH) ~/ 2)),
      _ => (x: 0, y: 0),
    };
  }

  Future<Map<String, dynamic>> _setKde(Map<String, dynamic> params) async {
    final outputs = await _kdeOutputs();
    final outputName = params['output'];
    final target = outputs.where((o) => '${o['name']}' == outputName).firstOrNull;
    if (target == null) throw RouteError('bad_params', 'output');

    final args = <String>[];
    for (final MapEntry(:key, :value) in params.entries) {
      switch (key) {
        case 'output':
          continue;
        case 'disabled':
          if (value is! bool) throw RouteError('bad_params', 'disabled');
          if (value && outputs.where((o) => o['enabled'] == true && '${o['name']}' != outputName).isEmpty) {
            throw RouteError('refused', tr('This is the only display that is on'));
          }
          args.add('output.$outputName.${value ? 'disable' : 'enable'}');
        case 'mode':
          if (value is! String) throw RouteError('bad_params', 'mode');
          final modes = (target['modes'] as List? ?? const []).whereType<Map>();
          final match = modes.where((m) => _kdeModeString(m) == value).firstOrNull;
          if (match == null) throw RouteError('bad_params', 'mode');
          args.add('output.$outputName.mode.${match['id']}');
        case 'scale':
          if (value is! num || !scales.contains(value.toDouble())) throw RouteError('bad_params', 'scale');
          args.add('output.$outputName.scale.${value.toDouble()}');
        case 'transform':
          if (value is! int || value < 0 || value > 3) throw RouteError('bad_params', 'transform (0–3)');
          args.add('output.$outputName.rotation.${_transformToKdeRotation(value)}');
        case 'vrr':
          if (value is! int || value < 0 || value > 2) throw RouteError('bad_params', 'vrr (0–2)');
          args.add('output.$outputName.vrrPolicy.${_vrrToKde(value)}');
        case 'position':
          if (value is! String || !(positions.contains(value) || RegExp(r'^-?\d{1,5}x-?\d{1,5}$').hasMatch(value))) {
            throw RouteError('bad_params', 'position');
          }
          final xy = _resolveKdePosition(value, '$outputName', outputs);
          args.add('output.$outputName.position.${xy.x},${xy.y}');
        case 'mirror':
          if (value != null && value is String && value.isNotEmpty) {
            throw RouteError('refused', tr('Mirroring is set in KDE System Settings'));
          }
        default:
          throw RouteError('bad_params', key);
      }
    }
    if (args.isEmpty) throw RouteError('bad_params', tr('nothing to change'));

    final before = (_unkept && _kdeUndoArgs != null) ? _kdeUndoArgs! : _kdeSnapshotArgs(outputs);
    final res = await ctx.runner.run(['kscreen-doctor', ...args], timeout: const Duration(seconds: 8));
    if (res.code != 0) {
      throw RouteError('command_failed', res.stderr.trim().isEmpty ? 'kscreen-doctor failed' : res.stderr.trim());
    }
    _kdeUndoArgs = before;
    _unkept = true;
    _armRevert();
    return {'canUndo': true, 'revertIn': keepFor.inSeconds};
  }

  Future<Map<String, dynamic>> get() async {
    if (ctx.desktop == DesktopId.kde) return _getKde();
    hypr.need();
    final list = (await hypr.json(['monitors', 'all']) as List).cast<Map>();
    final stored = (hypr.read()['monitors'] as Map);
    return {
      'monitors': [
        for (final m in list)
          {
            'name': m['name'],
            'description': m['description'],
            'enabled': m['disabled'] != true,
            'mode': '${m['width']}x${m['height']}@${(m['refreshRate'] as num).toStringAsFixed(2)}',
            'modes': [for (final x in (m['availableModes'] as List? ?? const [])) modeOf('$x')],
            'scale': (m['scale'] as num).toDouble(),
            'transform': m['transform'] ?? 0,
            'vrr': m['vrr'] == true,
            'position': '${m['x']}x${m['y']}',
            'mirror': m['mirrorOf'] == null || m['mirrorOf'] == 'none' ? null : m['mirrorOf'],
            'stored': stored[m['name']] ?? const {},
          },
      ],
      'scales': scales,
      'positions': positions,
      'canUndo': _undo != null,
      'pending': _unkept,
    };
  }

  /// `displays.set` {output, and any of: disabled, mode, scale, transform, vrr, position, mirror}.
  Future<Map<String, dynamic>> set(Map<String, dynamic> params) => _serial(() => _set(params));

  /// The checked change of a `displays.set`/`displays.store` call; `hdr` only for a store.
  Future<(Map, Map<String, Object?>)> _change(Map<String, dynamic> params, {bool store = false}) async {
    hypr.need();
    final output = params['output'];
    final now = (await get())['monitors'] as List;
    final mon = now.cast<Map>().where((m) => m['name'] == output).firstOrNull;
    if (mon == null) throw RouteError('bad_params', 'output');
    final change = <String, Object?>{};
    for (final MapEntry(:key, :value) in params.entries) {
      switch (key) {
        case 'output':
          continue;
        // The monitor follows the shared HDR switch (~/.local/state/maprisma-hdr/hyprland, Super+H).
        case 'hdr' when store:
          if (value != null && value is! bool) throw RouteError('bad_params', 'hdr');
          change[key] = value == true ? true : null;
        // Maprisma Display's scales snap to the mode (any 1/120 step), not to this page's list.
        case 'scale' when store:
          if (value is! num || !value.isFinite || value <= 0 || value > 10) throw RouteError('bad_params', 'scale');
          change[key] = value.toDouble();
        case 'disabled':
          if (value is! bool) throw RouteError('bad_params', 'disabled');
          if (value && now.cast<Map>().where((m) => m['enabled'] == true && m['name'] != output).isEmpty) {
            throw RouteError('refused', tr('This is the only display that is on'));
          }
          change[key] = value;
        case 'mode':
          if (value is! String || !(mon['modes'] as List).contains(value)) throw RouteError('bad_params', 'mode');
          change[key] = value;
        case 'scale':
          if (value is! num || !scales.contains(value.toDouble())) throw RouteError('bad_params', 'scale');
          change[key] = value.toDouble();
        case 'transform':
          if (value is! int || value < 0 || value > 3) throw RouteError('bad_params', 'transform (0–3)');
          change[key] = value;
        case 'vrr':
          if (value is! int || value < 0 || value > 2) throw RouteError('bad_params', 'vrr (0–2)');
          change[key] = value;
        case 'position':
          if (value is! String || !(positions.contains(value) || RegExp(r'^-?\d{1,5}x-?\d{1,5}$').hasMatch(value))) throw RouteError('bad_params', 'position');
          change[key] = value;
        case 'mirror':
          if (value != null && (value is! String || value == output || !now.cast<Map>().any((m) => m['name'] == value))) throw RouteError('bad_params', 'mirror');
          change[key] = value;
        default:
          throw RouteError('bad_params', key);
      }
    }
    if (change.isEmpty) throw RouteError('bad_params', tr('nothing to change'));
    return (mon, change);
  }

  /// `displays.store` {output, fields…}: Maprisma Display keeps a change it already made live
  /// (it asked "Keep?" itself), so no countdown here: the values are stored and the file
  /// written. One hypr-manager.lua for both apps. Not while a change of this page waits to be kept.
  Future<Map<String, dynamic>> store(Map<String, dynamic> params) => _serial(() async {
    if (_unkept) throw RouteError('refused', 'A display change in Maprisma Settings is waiting to be kept'); // for Maprisma Display (English only)
    final (mon, change) = await _change(params, store: true);
    return hypr.locked(() {
      final state = hypr.read();
      final monitors = state['monitors'] as Map<String, dynamic>;
      final output = params['output'] as String;
      final entry = Map<String, dynamic>.from((monitors[output] as Map?) ?? {'mode': mon['mode'], 'position': mon['position'], 'scale': mon['scale']});
      for (final MapEntry(:key, :value) in change.entries) {
        if (value == null) {
          entry.remove(key);
        } else {
          entry[key] = value;
        }
      }
      monitors[output] = entry;
      return hypr.write(state);
    });
  });

  Future<Map<String, dynamic>> _set(Map<String, dynamic> params) async {
    if (ctx.desktop == DesktopId.kde) {
      return _setKde(params);
    }
    final (mon, change) = await _change(params);
    final output = params['output'];
    return hypr.locked(() async {
      final state = hypr.read();
      // A change on top of one not kept yet goes back to where the first one started.
      final before = _unkept && _undo != null ? _undo! : {for (final e in (state['monitors'] as Map).entries) e.key as String: Map<String, dynamic>.from(e.value as Map)};
      final monitors = state['monitors'] as Map<String, dynamic>;
      // A monitor's line always carries its mode and position: Hyprland needs both.
      final entry = Map<String, dynamic>.from((monitors[output] as Map?) ?? {'mode': mon['mode'], 'position': mon['position'], 'scale': mon['scale']});
      for (final MapEntry(:key, :value) in change.entries) {
        if (value == null) {
          entry.remove(key);
        } else {
          entry[key] = value;
        }
      }
      monitors[output as String] = entry;
      // The countdown starts when the change is on screen (after the reload). Nothing changes here
      // before the write went through: a failed write keeps the undo and a running countdown.
      final written = await hypr.write(state);
      _undo = before;
      _unkept = true;
      _armRevert();
      return {...written, 'canUndo': true, 'revertIn': keepFor.inSeconds};
    });
  }

  /// (Re)starts the countdown. Each timer's go-back is bound to that timer: one that fired while
  /// a newer change was being written finds another timer in [_revert] and does nothing.
  void _armRevert() {
    _revert?.cancel();
    late final Timer t;
    t = Timer(keepFor, () => unawaited(_serial(() => _goBack(t))));
    _revert = t;
  }

  /// The change was not kept in time (in the queue: never in the middle of another change).
  Future<void> _goBack(Timer t) async {
    if (!identical(_revert, t)) return; // kept, undone or replaced by a newer countdown meanwhile
    _revert = null;
    if (!_unkept || (_undo == null && _kdeUndoArgs == null)) return;
    try {
      await _undoNow();
    } on Object {
      // The undo stays; try again after another [keepFor] (a busy lock, a file being replaced).
      if (_unkept && (_undo != null || _kdeUndoArgs != null) && _revert == null) _armRevert();
    }
  }

  /// `displays.keep`: the changes stay (and can't be undone any more); `kept: false` when they
  /// had gone back already.
  Future<Map<String, dynamic>> keep() => _serial(() async {
    final had = _unkept;
    _revert?.cancel();
    _revert = null;
    _unkept = false;
    _undo = null;
    _kdeUndoArgs = null;
    return {'kept': had};
  });

  /// `displays.undo`: the monitors as before the changes not kept yet.
  Future<Map<String, dynamic>> undo() => _serial(() {
    if (ctx.desktop == DesktopId.kde) return _undoKdeNow();
    hypr.need();
    return _undoNow();
  });

  Future<Map<String, dynamic>> _undoKdeNow() async {
    final before = _kdeUndoArgs;
    if (before == null) throw RouteError('unavailable', tr('Nothing to undo'));
    final res = await ctx.runner.run(['kscreen-doctor', ...before], timeout: const Duration(seconds: 8));
    if (res.code != 0) {
      throw RouteError('command_failed', res.stderr.trim().isEmpty ? 'kscreen-doctor failed' : res.stderr.trim());
    }
    _revert?.cancel();
    _revert = null;
    _kdeUndoArgs = null;
    _unkept = false;
    return {'undone': true};
  }

  /// Undo, countdown and pending state change only after the write went through, so a failed
  /// undo can be tried again (and the countdown keeps running).
  Future<Map<String, dynamic>> _undoNow() async {
    if (ctx.desktop == DesktopId.kde) return _undoKdeNow();
    final before = _undo;
    if (before == null) throw RouteError('unavailable', tr('Nothing to undo'));
    return hypr.locked(() async {
      final state = hypr.read();
      state['monitors'] = before;
      final written = await hypr.write(state);
      _revert?.cancel();
      _revert = null;
      _undo = null;
      _unkept = false;
      return written;
    });
  }
}
