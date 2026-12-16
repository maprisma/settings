import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'bar_cosmic.dart' show atomicWrite;
import 'catalog_model.dart' show DesktopId;
import 'context.dart';
import 'dir_list.dart' show readTextCapped;
import 'hypr_config.dart';
import 'kde_remove.dart' show iniValue;
import 'translations.dart';

/// Active window border thickness across KDE Plasma (maprisma-tiling), COSMIC (CosmicTheme
/// active_hint), and Hyprland (general:border_size via HyprConfig).
final class WindowBorderService {
  WindowBorderService(this.ctx) : hypr = HyprConfig(ctx);
  final Ctx ctx;
  final HyprConfig hypr;

  static const int minWidth = 0;
  static const int maxWidth = 16;
  static const int defaultWidth = 3;

  Future<void> _queue = Future.value();

  Future<T> _serial<T>(Future<T> Function() f) {
    final run = _queue.then((_) => f());
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  static int? _parseInt(String? raw) {
    if (raw == null) return null;
    final n = int.tryParse(raw.trim());
    if (n == null) return null;
    return n.clamp(minWidth, maxWidth);
  }

  String get _kwinrc => p.join(ctx.paths.config, 'kwinrc');
  bool get _hasKdeTiling =>
      Directory(p.join(ctx.paths.data, 'kwin', 'scripts', 'maprisma-tiling')).existsSync() ||
      iniValue(_kwinrc, 'Script-maprisma-tiling', 'borderWidth') != null ||
      iniValue(_kwinrc, 'Plugins', 'maprisma-tilingEnabled') != null;

  String _cosmicHintPath(String mode, {bool builder = false}) => p.join(
        ctx.paths.config,
        'cosmic',
        builder ? 'com.system76.CosmicTheme.$mode.Builder' : 'com.system76.CosmicTheme.$mode',
        'v1',
        'active_hint',
      );

  bool _cosmicIsDark() {
    final text = readTextCapped(
      File(p.join(ctx.paths.config, 'cosmic', 'com.system76.CosmicTheme.Mode', 'v1', 'is_dark')),
      maxBytes: 256,
      followLinks: false,
    );
    return text?.trim() != 'false';
  }

  int _readCosmic() {
    final primary = _cosmicIsDark() ? 'Dark' : 'Light';
    final fallback = primary == 'Dark' ? 'Light' : 'Dark';
    for (final path in [
      _cosmicHintPath(primary),
      _cosmicHintPath(fallback),
      _cosmicHintPath(primary, builder: true),
      _cosmicHintPath(fallback, builder: true),
    ]) {
      final parsed = _parseInt(readTextCapped(File(path), maxBytes: 256, followLinks: false));
      if (parsed != null) return parsed;
    }
    return defaultWidth;
  }

  Future<int> _readHypr() async {
    final state = hypr.read();
    final stored = state['border_size'];
    if (stored is int && stored >= minWidth && stored <= maxWidth) return stored;
    final r = await ctx.runner.run(['hyprctl', 'getoption', 'general:border_size', '-j'], timeout: const Duration(seconds: 5));
    if (r.code == 0) {
      try {
        final decoded = jsonDecode(r.stdout);
        if (decoded is Map && decoded['int'] is int) {
          return (decoded['int'] as int).clamp(minWidth, maxWidth);
        }
      } on FormatException {
        // Fall back to Hyprland's default if hyprctl output cannot be parsed.
      }
    }
    return 2;
  }

  Future<Map<String, dynamic>> get() async => switch (ctx.desktop) {
        DesktopId.kde => _getKde(),
        DesktopId.cosmic => _getCosmic(),
        DesktopId.hyprland => await _getHypr(),
        DesktopId.other => throw RouteError('unavailable', tr('Only on KDE Plasma, COSMIC, or Hyprland')),
      };

  Map<String, dynamic> _getKde() {
    if (ctx.runner.which('kwriteconfig6') == null || !_hasKdeTiling) {
      throw RouteError('unavailable', tr('Requires Maprisma Tiling on KDE Plasma'));
    }
    final width = _parseInt(iniValue(_kwinrc, 'Script-maprisma-tiling', 'borderWidth')) ?? defaultWidth;
    return {
      'desktop': 'kde',
      'width': width,
      'min': minWidth,
      'max': maxWidth,
      'default': defaultWidth,
      'overridden': width != defaultWidth,
      'writable': true,
    };
  }

  Map<String, dynamic> _getCosmic() {
    final cosmicDir = Directory(p.join(ctx.paths.config, 'cosmic'));
    if (!cosmicDir.existsSync()) {
      throw RouteError('unavailable', tr('COSMIC configuration directory not found'));
    }
    final width = _readCosmic();
    return {
      'desktop': 'cosmic',
      'width': width,
      'min': minWidth,
      'max': maxWidth,
      'default': defaultWidth,
      'overridden': width != defaultWidth,
      'writable': true,
    };
  }

  Future<Map<String, dynamic>> _getHypr() async {
    hypr.need();
    final state = hypr.read();
    final width = await _readHypr();
    return {
      'desktop': 'hyprland',
      'width': width,
      'min': minWidth,
      'max': maxWidth,
      'default': 2,
      'overridden': state.containsKey('border_size'),
      'writable': true,
    };
  }

  Future<Map<String, dynamic>> _set(int raw) async {
    switch (ctx.desktop) {
      case DesktopId.kde:
        _getKde();
        final r = await ctx.runner.run([
          'kwriteconfig6',
          '--file',
          'kwinrc',
          '--group',
          'Script-maprisma-tiling',
          '--key',
          'borderWidth',
          '$raw',
        ], timeout: const Duration(seconds: 5));
        if (r.code != 0) {
          throw RouteError('command_failed', r.stderr.trim().isEmpty ? 'kwriteconfig6 failed' : r.stderr.trim());
        }
        if (ctx.runner.which('qdbus6') != null) {
          await ctx.runner.run(['qdbus6', 'org.kde.KWin', '/KWin', 'reconfigure'], timeout: const Duration(seconds: 8));
        }
      case DesktopId.cosmic:
        _getCosmic();
        for (final mode in const ['Dark', 'Light']) {
          atomicWrite(_cosmicHintPath(mode), '$raw\n');
          final builder = File(_cosmicHintPath(mode, builder: true));
          if (builder.parent.existsSync()) {
            atomicWrite(builder.path, '$raw\n');
          }
        }
      case DesktopId.hyprland:
        hypr.need();
        final state = hypr.read();
        state['border_size'] = raw;
        await hypr.write(state);
      case DesktopId.other:
        throw RouteError('unavailable', tr('Only on KDE Plasma, COSMIC, or Hyprland'));
    }
    return get();
  }

  Future<Map<String, dynamic>> set(Map<String, dynamic> params) => _serial(() async {
        final raw = params['width'];
        if (raw is! int || raw < minWidth || raw > maxWidth) {
          throw RouteError('bad_request', tr('Border width must be between 0 and 16 px'));
        }
        return _set(raw);
      });

  Future<Map<String, dynamic>> reset() => _serial(() async {
        if (ctx.desktop == DesktopId.hyprland) {
          hypr.need();
          final state = hypr.read();
          state.remove('border_size');
          await hypr.write(state);
          return get();
        }
        return _set(defaultWidth);
      });
}
