import 'translations.dart';
import 'dart:convert';
import 'dart:io';

import 'package:maprisma_theme_core/maprisma_theme_core.dart' as mt;
import 'package:path/path.dart' as p;

import 'context.dart';

/// Keep using the installed CLI for existing workflows. The embedded engine
/// also supports a standalone library and the full Linux wallpaper editor.
final class ThemeViewService {
  ThemeViewService(this.ctx);
  final Ctx ctx;

  mt.CoreService? _engine;
  String? _share;

  mt.CoreService get _library {
    // Installing or removing Theme through Settings can change the bundle
    // while this backend is running. Keep undo receipts between normal calls.
    final environment = _environment();
    final share = environment['MAPRISMA_THEME_SHARE'];
    if (_engine == null || share != _share) {
      _engine?.dispose();
      _engine = mt.CoreService(environment: environment);
      _share = share;
    }
    return _engine!;
  }

  // Resolve the CLI symlink, including AppImage and non-default installs.
  // Its themes and templates must come from the same bundle as the list.
  Map<String, String> _environment() {
    final env = ctx.environment;
    if (env.containsKey('MAPRISMA_THEME_SHARE')) return env;
    final exe = binary();
    if (exe != null) {
      try {
        final bin = p.dirname(File(exe).resolveSymbolicLinksSync());
        for (final dir in ['../share/maprisma-theme', 'share/maprisma-theme', 'data/maprisma-theme']) {
          final share = p.normalize(p.join(bin, dir));
          if (Directory(p.join(share, 'themes')).existsSync()) {
            return {...env, 'MAPRISMA_THEME_SHARE': share};
          }
        }
      } on FileSystemException {
        // A missing installation still has the per-user library.
      }
    }
    return env;
  }

  bool get _standalone => Platform.isLinux && binary() == null;

  Future<Map<String, dynamic>> _call(String route, Map<String, dynamic> params) async {
    try {
      return await _library.call(route, params);
    } on mt.RouteError catch (e) {
      throw RouteError(e.code, e.message);
    } on mt.ServiceError catch (e) {
      throw RouteError(e.code, e.reason);
    }
  }

  /// Explicit allowlist. Settings must never expose arbitrary Theme commands.
  static const libraryRoutes = {
    'wallpapers.list', 'wallpapers.add_files', 'wallpapers.add_clipboard',
    'wallpapers.hide', 'wallpapers.delete', 'wallpapers.undo_delete',
    'auto.workspace_wallpapers', 'auto.set_workspace_wallpaper',
    'wallhaven.search', 'wallhaven.thumb', 'wallhaven.add', 'wallhaven.preview',
    'looks.get', 'looks.set', 'slideshow',
    'themes.favorite', 'custom.from_wallpaper', 'custom.save',
  };

  Future<Map<String, dynamic>> library(String route, Map<String, dynamic> params) {
    if (!Platform.isLinux || !libraryRoutes.contains(route)) throw RouteError('unknown_route', route);
    if (route == 'slideshow') return _slideshow(params);
    if (route == 'looks.set') {
      return _call(route, {'slug': params['slug'], 'look': params['look']});
    }
    if (route == 'custom.save') {
      return _call(route, {for (final k in ['name', 'colors', 'wallpaper']) k: params[k]});
    }
    return _call(route, params);
  }

  Future<Map<String, dynamic>> _slideshow(Map<String, dynamic> params) async {
    final result = params.containsKey('minutes')
        ? await _call('settings.set', {'key': 'slideshow_minutes', 'value': params['minutes']})
        : await _call('settings.get', {});
    return {'minutes': result['settings']['slideshow_minutes']};
  }

  static final slugRe = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9._+-]*$');
  static final _hex = RegExp(r'^#[0-9a-fA-F]{6}$');

  /// `$MAPRISMA_THEME_CORE` (an absolute program, for trying a new Theme build), else
  /// `~/.local/bin/maprisma-theme-core` (where Theme installs it), else the one on PATH.
  String? binary() {
    final own = ctx.environment['MAPRISMA_THEME_CORE'];
    if (own != null && own.startsWith('/') && ctx.runner.which(own) != null) return own;
    final local = p.join(ctx.paths.bin, 'maprisma-theme-core');
    if (ctx.runner.which(local) != null) return local;
    return ctx.runner.which('maprisma-theme-core');
  }

  String _need() => binary() ?? (throw RouteError('not_installed', tr('Maprisma Theme is not installed')));

  Future<Map<String, dynamic>> _run(List<String> args, Duration timeout) async {
    final r = await ctx.runner.run([_need(), ...args], timeout: timeout);
    Object? v;
    try {
      v = jsonDecode(r.stdout.trim().split('\n').lastWhere((l) => l.trim().isNotEmpty, orElse: () => ''));
    } on FormatException {
      v = null;
    }
    if (v is Map<String, dynamic>) {
      final error = v['error'];
      if (error is String) {
        // An older Theme core doesn't know `list` yet.
        if (error == 'bad_args') throw RouteError('too_old', tr('Update Maprisma Theme to pick its themes here'));
        throw RouteError(error, v['message'] is String ? v['message'] as String : null);
      }
      if (r.ok) return v;
    }
    if (r.code == 124) throw RouteError('timeout', tr('Maprisma Theme took too long'));
    throw RouteError('failed', r.stderr.trim().isEmpty ? trf('exit {0}', [r.code]) : r.stderr.trim().split('\n').first);
  }

  /// One theme as the page shows it; null when the entry is unusable.
  static Map<String, dynamic>? clean(Object? t) {
    if (t is! Map || t['slug'] is! String || !slugRe.hasMatch(t['slug'] as String)) return null;
    final colors = t['colors'] is Map ? t['colors'] as Map : const {};
    final preview = t['preview'];
    final hasPreview = preview is String && preview.startsWith('/') && File(preview).existsSync();
    final walls = [
      if (t['wallpapers'] is List)
        for (final w in (t['wallpapers'] as List).take(maxWallpapers))
          if (w is String && w.startsWith('/') && !w.contains('\n') && File(w).existsSync()) w,
    ];
    final pinned = t['pinned_wallpaper'];
    final pinnedWallpaper = t['current'] == true && pinned is String && walls.contains(pinned) ? pinned : null;
    return {
      'slug': t['slug'],
      'name': t['name'] is String && (t['name'] as String).trim().isNotEmpty ? (t['name'] as String).trim() : t['slug'],
      'current': t['current'] == true,
      'favorite': t['favorite'] == true,
      'preview': hasPreview ? preview : null,
      // A theme without a preview can flip from its colour swatches.
      'wallpapers': walls,
      if (!hasPreview && walls.isEmpty) 'load_wallpapers': true,
      'pinned_wallpaper': ?pinnedWallpaper,
      'mode': colors['mode'] == 'light' ? 'light' : 'dark',
      'colors': {
        for (final k in ['background', 'foreground', 'accent', 'red', 'green', 'yellow', 'blue', 'magenta', 'cyan'])
          if (colors[k] is String && _hex.hasMatch(colors[k] as String)) k: colors[k],
      },
    };
  }

  static const maxWallpapers = 64;

  /// Theme's brief list omits the pictures when the theme has no cover.
  /// Ask only for a selected theme, so loading the grid stays a single call.
  Future<Map<String, dynamic>> wallpapers(Map<String, dynamic> params) async {
    final slug = params['slug'];
    if (slug is! String || !slugRe.hasMatch(slug)) throw RouteError('bad_params', 'slug');
    final v = _standalone ? await _call('wallpapers.list', {'slug':slug}) : await _run(['call', 'wallpapers.list', jsonEncode({'slug': slug})], const Duration(seconds: 20));
    final entries = v['wallpapers'];
    if (v['slug'] != slug || entries is! List) return {'wallpapers': <String>[]};
    final visible = entries.whereType<Map>().where((w) => w['hidden'] != true && w['problem'] == null);
    final paths = <String>[];
    String? pinned;
    for (final w in visible) {
      final path = w['path'];
      if (path is! String || !path.startsWith('/') || path.contains('\n') || !File(path).existsSync()) continue;
      if (v['current'] == true && w['shown'] == true) pinned = path;
      paths.add(path);
      if (paths.length == maxWallpapers) break;
    }
    if (pinned != null) {
      paths.remove(pinned);
      paths.insert(0, pinned);
    }
    return {'wallpapers': paths, 'pinned_wallpaper': ?pinned};
  }
  static const flipDelays = <num>[0, 0.5, 1, 1.5, 2, 3, 5, 10];

  /// Maprisma Theme's preview settings ("3D flip to wallpaper on hover", its delay, "Auto-rotate
  /// big preview"), checked as Theme checks them; defaults as Theme's.
  static Map<String, dynamic> previewSettings(Object? raw) {
    final m = raw is Map ? raw : const {};
    final delay = m['preview_flip_delay'];
    return {
      'preview_flip_3d': m['preview_flip_3d'] is bool ? m['preview_flip_3d'] : true,
      'preview_flip_delay': delay is num && flipDelays.any((c) => c.toDouble() == delay.toDouble()) ? delay.toDouble() : 2.0,
      'preview_big_auto_rotate': m['preview_big_auto_rotate'] is bool ? m['preview_big_auto_rotate'] : true,
    };
  }

  /// An older Theme core's list has no settings: Theme's settings.json, read only (small, a
  /// regular file), else the defaults.
  Map<String, dynamic> _settingsFile() {
    try {
      final f = File(p.join(ctx.paths.config, 'maprisma-theme/settings.json'));
      if (FileSystemEntity.typeSync(f.path, followLinks: false) != FileSystemEntityType.file || f.lengthSync() > 256 * 1024) {
        return previewSettings(null);
      }
      return previewSettings(jsonDecode(f.readAsStringSync()));
    } on Object {
      return previewSettings(null);
    }
  }

  /// `theme.list`: {current, themes: [{slug, name, current, favorite, preview, wallpapers, mode,
  /// colors}], settings: {preview_flip_3d, preview_flip_delay, preview_big_auto_rotate}} in
  /// Theme's order, without the themes hidden there.
  Future<Map<String, dynamic>> list() async {
    final v = _standalone ? await _call('themes.brief', {}) : await _run(['list'], const Duration(seconds: 20));
    final themes = [
      for (final t in v['themes'] is List ? v['themes'] as List : const [])
        if (t is Map && t['hidden'] != true) ?clean(t),
    ];
    return {
      'current': v['current'] is String ? v['current'] : '',
      'themes': themes,
      'settings': v['settings'] is Map ? previewSettings(v['settings']) : _settingsFile(),
    };
  }

  static String? _validWallpaper(Object? v) {
    if (v == null) return null;
    if (v is! String || !v.startsWith('/') || v.contains('\n') || v.contains('\x00') || v.length > 4096) {
      throw RouteError('bad_params', 'wallpaper');
    }
    return v;
  }

  /// `theme.apply` {slug, wallpaper?}: Theme core's answer (what was done).
  Future<Map<String, dynamic>> apply(Map<String, dynamic> params) async {
    final slug = params['slug'];
    if (slug is! String || !slugRe.hasMatch(slug)) throw RouteError('bad_params', 'slug');
    final wallpaper = _validWallpaper(params['wallpaper']);
    if (_standalone) return _call('themes.apply', {'slug':slug,'wallpaper':?wallpaper});
    return _run(['apply', slug, ?wallpaper], const Duration(seconds: 120));
  }

  /// `theme.set_wallpaper` {slug, path}: sets the desktop wallpaper for the current theme.
  Future<Map<String, dynamic>> setWallpaper(Map<String, dynamic> params) async {
    final slug = params['slug'];
    if (slug is! String || !slugRe.hasMatch(slug)) throw RouteError('bad_params', 'slug');
    final path = _validWallpaper(params['path']);
    if (path == null) throw RouteError('bad_params', 'path');
    if (_standalone) return _call('wallpapers.set', {'slug':slug,'path':path});
    return _run(['bg', 'set', slug, path], const Duration(seconds: 30));
  }
}
